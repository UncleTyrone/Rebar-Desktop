# lib/ModManager.ps1: Unified Mods Manager for Rebar:
# - Security guards: PE64/AMD64 DLL header check, zip-slip & proxy DLL blocklist, SHA-256 verification
# - Automatic prerequisite manager: VISE (letilav0/VISE) & ViceHook.dll
# - 12 curated 1-click mods with real AmericasLauncher endpoints (GitHub + Gitea)
# - Community catalog entries for Robbery Partner and the Eq Transmission Control fork
# - Unified Catalog merging Curated + community catalog + PortWatch VI (live) + gta6-mods.fr (live WordPress REST API)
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

function Test-RebarModFileSame([string]$Left, [string]$Right) {
    try {
        if (-not [IO.File]::Exists($Left) -or -not [IO.File]::Exists($Right)) { return $false }
        if (([IO.FileInfo]$Left).Length -ne ([IO.FileInfo]$Right).Length) { return $false }
        return ((Get-RebarFileSha256 $Left) -eq (Get-RebarFileSha256 $Right))
    } catch { return $false }
}

function Copy-RebarModFile([string]$Source, [string]$Dest, [bool]$NewerOnly = $false) {
    if (-not [IO.File]::Exists($Source)) { return $false }
    if ((Get-Command -Name Test-IsLinkedPath -CommandType Function -ErrorAction SilentlyContinue) -and (Test-IsLinkedPath $Source)) { return $false }
    $dir = [IO.Path]::GetDirectoryName($Dest)
    if ($dir -ne "" -and -not [IO.Directory]::Exists($dir)) { [void][IO.Directory]::CreateDirectory($dir) }
    if ([IO.File]::Exists($Dest)) {
        # A copy keeps the source's time, so the same time and size is the same file: no need to hash it.
        $si = New-Object IO.FileInfo $Source
        $di = New-Object IO.FileInfo $Dest
        if ($si.Length -eq $di.Length -and $si.LastWriteTimeUtc -eq $di.LastWriteTimeUtc) { return $true }
        if ($NewerOnly -and $si.LastWriteTimeUtc -le $di.LastWriteTimeUtc) { return $true }
    }
    if ([IO.File]::Exists($Dest) -and (Test-RebarModFileSame $Source $Dest)) { return $true }
    $last = $null
    for ($i = 0; $i -lt 10; $i++) {
        try {
            [IO.File]::Copy($Source, $Dest, $true)
            return $true
        } catch {
            $last = $_
            Start-Sleep -Milliseconds 200
        }
    }
    # A loaded or scanned copy can stay locked. Keep the file that is already there.
    if ([IO.File]::Exists($Dest)) { return $true }
    if ($null -ne $last) { throw $last }
    $false
}

function Copy-RebarModTree([string]$Source, [string]$Dest, [bool]$NewerOnly = $false) {
    if (-not [IO.Directory]::Exists($Source)) { return 0 }
    if ((Get-Command -Name Test-IsLinkedPath -CommandType Function -ErrorAction SilentlyContinue) -and (Test-IsLinkedPath $Source)) { return 0 }
    [void][IO.Directory]::CreateDirectory($Dest)
    $n = 0
    foreach ($file in @([IO.Directory]::GetFiles($Source))) {
        if (Copy-RebarModFile $file ([IO.Path]::Combine($Dest, [IO.Path]::GetFileName($file))) $NewerOnly) { $n++ }
    }
    foreach ($dir in @([IO.Directory]::GetDirectories($Source))) {
        $n += Copy-RebarModTree $dir ([IO.Path]::Combine($Dest, [IO.Path]::GetFileName($dir))) $NewerOnly
    }
    $n
}

# ---------------------------------------------------------------- Build folder clone of Rebar\mods
# Each build folder holds real copies of what is in Rebar\mods, laid out the same way: plugins, profiles,
# scripts, the loose mod files, and each mod's own folder, all directly inside the build. rebar-mods.sync beside
# rebar.exe lists what the last sync placed there, so a file removed from Rebar\mods is removed from the
# build too, and a file the user dropped into the build folder is taken into Rebar\mods.

function Get-RebarModsCloneMarker([string]$ExeDir) {
    [IO.Path]::Combine($ExeDir, "rebar-mods.sync")
}

function Test-RebarModsClone([string]$ExeDir) {
    ($ExeDir -ne "") -and [IO.File]::Exists((Get-RebarModsCloneMarker $ExeDir))
}

function Get-RebarModCloneFiles([string]$Root, [bool]$Recurse) {
    # relative path (lower case) -> @{ Rel; Path }. Linked folders and files are not followed.
    $map = @{}
    if (-not [IO.Directory]::Exists($Root)) { return $map }
    $stack = New-Object 'System.Collections.Generic.Stack[string]'
    $stack.Push($Root)
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        foreach ($f in @([IO.Directory]::GetFiles($dir))) {
            if (Test-IsLinkedPath $f) { continue }
            $rel = $f.Substring($Root.Length).TrimStart('\')
            $map[$rel.ToLowerInvariant()] = @{ Rel = $rel; Path = $f }
        }
        if ($Recurse) {
            foreach ($d in @([IO.Directory]::GetDirectories($dir))) {
                if (-not (Test-IsLinkedPath $d)) { $stack.Push($d) }
            }
        }
    }
    $map
}

function Test-RebarModsCompanionFolder([string]$ModsRoot, [string]$Leaf) {
    # A folder a loose .dll reads beside itself (carswap beside carswap.dll, menyooStuff beside the trainer).
    if ([string]::IsNullOrWhiteSpace($ModsRoot) -or [string]::IsNullOrWhiteSpace($Leaf)) { return $false }
    if ($Leaf -ieq "menyooStuff") { return $true }
    $dll = [IO.Path]::Combine($ModsRoot, $Leaf + ".dll")
    ([IO.File]::Exists($dll) -or [IO.File]::Exists($dll + ".off"))
}

function Sync-RebarModClone([string]$Store, [string]$Dest, [string]$Tag, [bool]$Recurse, $Previous, $Keep, [string[]]$SkipNames = @(), [switch]$BuildRoot) {
    # Makes $Dest a copy of $Store. A file in both that differs: the newer one wins, so an edit made in the
    # build folder (a tuned .ini) is kept. A file only in $Dest: removed when the last sync put it there and
    # Rebar\mods no longer has it, else taken into Rebar\mods. Returns the number of files written.
    if (-not [IO.Directory]::Exists($Store)) { return 0 }
    if (Test-NtfsJunction $Dest) {
        try { [void](Remove-NtfsJunction $Dest) } catch { return 0 }
    }
    if ([IO.File]::Exists($Dest)) { return 0 }
    [void][IO.Directory]::CreateDirectory($Dest)
    $storeFull = [IO.Path]::GetFullPath($Store).TrimEnd('\')
    $destFull = [IO.Path]::GetFullPath($Dest).TrimEnd('\')
    $s = Get-RebarModCloneFiles $storeFull $Recurse
    $d = Get-RebarModCloneFiles $destFull $Recurse
    $skip = @{}
    foreach ($name in @($SkipNames)) {
        if ([string]$name -ne "") { $skip[$name.ToLowerInvariant()] = $true }
    }
    $n = 0
    foreach ($key in @($s.Keys)) {
        $leafName = [IO.Path]::GetFileName([string]$s[$key].Rel)
        $leaf = $leafName.ToLowerInvariant()
        if ($skip.ContainsKey($leaf)) { continue }
        if ($BuildRoot -and (Test-RebarBuildOwnedName $leafName)) { continue }
        $sp = [string]$s[$key].Path
        $dp = if ($d.ContainsKey($key)) { [string]$d[$key].Path } else { [IO.Path]::Combine($destFull, [string]$s[$key].Rel) }
        try {
            if ([IO.File]::Exists($dp)) {
                $si = New-Object IO.FileInfo $sp
                $di = New-Object IO.FileInfo $dp
                if ($si.Length -eq $di.Length -and $si.LastWriteTimeUtc -eq $di.LastWriteTimeUtc) { }
                elseif ($di.LastWriteTimeUtc -gt $si.LastWriteTimeUtc.AddSeconds(2)) { if (Copy-RebarModFile $dp $sp) { $n++ } }
                elseif (Copy-RebarModFile $sp $dp) { $n++ }
            } elseif (Copy-RebarModFile $sp $dp) { $n++ }
        } catch { }
        [void]$Keep.Add("$Tag/$key")
    }
    foreach ($key in @($d.Keys)) {
        if ($s.ContainsKey($key)) { continue }
        $leafName = [IO.Path]::GetFileName([string]$d[$key].Rel)
        $leaf = $leafName.ToLowerInvariant()
        if ($skip.ContainsKey($leaf)) { continue }
        if ($BuildRoot -and (Test-RebarBuildOwnedName $leafName)) { continue }
        $dp = [string]$d[$key].Path
        if ($Previous.Contains("$Tag/$key")) {
            try { [IO.File]::Delete($dp) } catch { [void]$Keep.Add("$Tag/$key") }
        } else {
            if ($BuildRoot -and -not (Test-RebarRootModFile $leafName)) { continue }
            try {
                if (Copy-RebarModFile $dp ([IO.Path]::Combine($storeFull, [string]$d[$key].Rel))) { $n++ }
                [void]$Keep.Add("$Tag/$key")
            } catch { }
        }
    }
    $n
}

function Test-RebarViseDllFile([string]$Path) {
    # A VISE runtime DLL has to be a real PE64 image. A short marker file beside rebar.exe
    # stops Windows from starting the build, so nv-profile cannot read the shader heap.
    if ([string]::IsNullOrWhiteSpace($Path) -or -not [IO.File]::Exists($Path)) { return $false }
    $leaf = [IO.Path]::GetFileName($Path)
    if ($leaf.EndsWith(".off", [StringComparison]::OrdinalIgnoreCase)) { $leaf = $leaf.Substring(0, $leaf.Length - 4) }
    if ([IO.Path]::GetExtension($leaf).ToLowerInvariant() -ne ".dll") { return $true }
    Test-Pe64Binary $Path
}

function Test-RebarViseFilePresent([string]$Path) {
    if (Test-RebarViseDllFile $Path) { return $true }
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    Test-RebarViseDllFile ($Path + ".off")
}

function Clear-RebarBrokenViseDlls([string]$Dir) {
    if ([string]::IsNullOrWhiteSpace($Dir) -or -not [IO.Directory]::Exists($Dir)) { return 0 }
    $removed = 0
    foreach ($name in @("xinput1_4.dll", "vise_core.dll", "ViceHook.dll")) {
        foreach ($leaf in @($name, ($name + ".off"))) {
            $path = [IO.Path]::Combine($Dir, $leaf)
            if (-not [IO.File]::Exists($path)) { continue }
            if (Test-Pe64Binary $path) { continue }
            try { [IO.File]::Delete($path); $removed++ } catch { }
        }
    }
    $removed
}

function Test-RebarViseStore {
    $store = Get-RebarViseStoreDir
    $x = [IO.Path]::Combine($store, "xinput1_4.dll")
    $c = [IO.Path]::Combine($store, "vise_core.dll")
    (Test-RebarViseFilePresent $x) -and (Test-RebarViseFilePresent $c)
}

function Test-RebarViseHostsViceHook {
    # VISE is installed with its own ViceHook.dll, so no other copy is wanted.
    (Test-RebarViseStore) -and (Test-RebarViseFilePresent ([IO.Path]::Combine((Get-RebarViseStoreDir), "ViceHook.dll")))
}

function Update-RebarStagingLayout {
    # Earlier versions kept VISE in Rebar\mods\vise, and a second ViceHook.dll in the root that blocked VISE's own.
    # VISE's files move to the root, where a build has them. $false: not possible now (the game is running).
    $root = Get-RebarModsRoot
    $old = [IO.Path]::Combine($root, "vise")
    if (-not [IO.Directory]::Exists($old)) { return $true }
    if ([string]$env:REBAR_MODS_ROOT -eq "" -and
        (Get-Command -Name Get-RunningRuntimeProcesses -CommandType Function -ErrorAction SilentlyContinue) -and @(Get-RunningRuntimeProcesses).Count -gt 0) { return $false }
    try {
        foreach ($name in @(Get-RebarViseRuntimeNames)) {
            $from = [IO.Path]::Combine($old, $name)
            $to = [IO.Path]::Combine($root, $name)
            if (-not ([IO.File]::Exists($from) -or [IO.File]::Exists("$from.off"))) { continue }
            foreach ($stale in @($to, "$to.off")) { if ([IO.File]::Exists($stale)) { [IO.File]::Delete($stale) } }
            foreach ($end in @("", ".off")) { if ([IO.File]::Exists("$from$end")) { [IO.File]::Move("$from$end", "$to$end") } }
        }
        if (@([IO.Directory]::GetFileSystemEntries($old)).Count -eq 0) { [IO.Directory]::Delete($old) }
    } catch { return $false }
    $true
}

function Get-RebarViseRuntimeNames {
    @("xinput1_4.dll", "vise_core.dll", "ViceHook.dll", "vise.ini", "vise-bundle.json")
}

function Get-RebarBuildOwnedNames {
    # Files the build itself owns. A mods sync leaves these where they are.
    $names = @(
        "rebar.exe", "install.bat", "readme.txt", "rebar-mods.sync", "bindings.ini",
        "sdl3.dll", "sdl3-license.txt", "dxgi.dll", "d3d12.dll", "d3d12core.dll", "dxcore.dll",
        "nvngx_dlss.dll", "nvngx_dlssd.dll", "nvngx_dlssg.dll",
        "sl.interposer.dll", "sl.common.dll", "sl.dlss.dll", "sl.dlss_g.dll", "sl.pcl.dll", "sl.reflex.dll",
        "optiscaler.ini", "optiscaler.ini.before-rebar", "rebar-optiscaler-files.txt"
    )
    $names += @(Get-RebarViseRuntimeNames)
    $names
}

function Test-RebarBuildOwnedName([string]$Leaf) {
    $name = [IO.Path]::GetFileName([string]$Leaf)
    if ($name.EndsWith(".off", [StringComparison]::OrdinalIgnoreCase)) { $name = $name.Substring(0, $name.Length - 4) }
    $lower = $name.ToLowerInvariant()
    if ((Get-RebarBuildOwnedNames) -contains $lower) { return $true }
    if ($lower.StartsWith("nvngx_") -or $lower.StartsWith("rtxmfg") -or $lower.StartsWith("optiscaler") -or $lower.StartsWith("sl.")) { return $true }
    $false
}

function Test-RebarRootModFile([string]$Leaf) {
    # A loose file that belongs with the mods, not with the build itself.
    if (Test-RebarBuildOwnedName $Leaf) { return $false }
    $name = [IO.Path]::GetFileName([string]$Leaf)
    if ($name.EndsWith(".off", [StringComparison]::OrdinalIgnoreCase)) { $name = $name.Substring(0, $name.Length - 4) }
    $ext = [IO.Path]::GetExtension($name).ToLowerInvariant()
    @(".dll", ".asi", ".ini", ".pak", ".json", ".toml", ".cfg", ".txt", ".log", ".state", ".xml") -contains $ext
}

function Move-RebarLegacyBuildModsUp([string]$ExeDir) {
    # An earlier launcher put loose mods in <build>\mods. Move them up so the build matches Rebar\mods.
    $old = [IO.Path]::Combine($ExeDir, "mods")
    if (-not [IO.Directory]::Exists($old) -or (Test-IsLinkedPath $old)) { return }
    foreach ($file in @([IO.Directory]::GetFiles($old))) {
        $leaf = [IO.Path]::GetFileName($file)
        if (Test-RebarBuildOwnedName $leaf) { continue }
        $dest = [IO.Path]::Combine($ExeDir, $leaf)
        if ([IO.File]::Exists($dest) -or [IO.Directory]::Exists($dest)) { continue }
        try { [IO.File]::Move($file, $dest) } catch { }
    }
    foreach ($sub in @([IO.Directory]::GetDirectories($old))) {
        if (Test-IsLinkedPath $sub) { continue }
        $leaf = [IO.Path]::GetFileName($sub)
        $dest = [IO.Path]::Combine($ExeDir, $leaf)
        if ([IO.Directory]::Exists($dest) -or [IO.File]::Exists($dest)) { continue }
        try { [IO.Directory]::Move($sub, $dest) } catch { }
    }
}

function Clear-RebarLegacyBuildMods([string]$ExeDir) {
    $old = [IO.Path]::Combine($ExeDir, "mods")
    if (-not [IO.Directory]::Exists($old) -or (Test-IsLinkedPath $old)) { return }
    $store = Get-RebarModsRoot
    foreach ($file in @([IO.Directory]::GetFiles($old))) {
        $leaf = [IO.Path]::GetFileName($file)
        $kept = [IO.File]::Exists([IO.Path]::Combine($ExeDir, $leaf)) -or [IO.File]::Exists([IO.Path]::Combine($store, $leaf))
        if ($kept) { try { [IO.File]::Delete($file) } catch { } }
    }
    foreach ($sub in @([IO.Directory]::GetDirectories($old))) {
        if (Test-IsLinkedPath $sub) { continue }
        $leaf = [IO.Path]::GetFileName($sub)
        if (-not [IO.Directory]::Exists([IO.Path]::Combine($ExeDir, $leaf))) { continue }
        try { [IO.Directory]::Delete($sub, $true) } catch { }
    }
    if (@([IO.Directory]::GetFileSystemEntries($old)).Count -eq 0) { try { [IO.Directory]::Delete($old) } catch { } }
}

function Import-RebarModsFromExeDir([string]$ExeDir) {
    if ([string]::IsNullOrWhiteSpace($ExeDir) -or -not [IO.Directory]::Exists($ExeDir)) { return 0 }
    $n = 0
    $modsRoot = Get-RebarModsRoot
    $viseStore = Get-RebarViseStoreDir
    [void](Clear-RebarBrokenViseDlls $viseStore)
    $hasVise = (Test-RebarViseDllFile ([IO.Path]::Combine($ExeDir, "xinput1_4.dll"))) -and (Test-RebarViseDllFile ([IO.Path]::Combine($ExeDir, "vise_core.dll")))
    if ($hasVise) {
        # A ViceHook.dll already here without VISE is a standalone one: VISE's own replaces it, whatever its date.
        $hadVise = Test-RebarViseStore
        foreach ($name in @(Get-RebarViseRuntimeNames)) {
            $src = [IO.Path]::Combine($ExeDir, $name)
            if (-not (Test-RebarViseDllFile $src)) { continue }
            if (Copy-RebarModFile $src ([IO.Path]::Combine($viseStore, $name)) ($hadVise -or $name -ine "ViceHook.dll")) { $n++ }
        }
        # A build folder Rebar already clones into is kept in step by Sync-RebarManagedMods; only a folder it has
        # not cloned into yet (an older install) is read here, and only files newer than Rebar\mods' own.
        if (-not (Test-RebarModsClone $ExeDir)) {
            $n += Copy-RebarModTree ([IO.Path]::Combine($ExeDir, "plugins")) (Get-RebarPluginsStoreDir) $true
            $n += Copy-RebarModTree ([IO.Path]::Combine($ExeDir, "profiles")) (Get-RebarProfilesStoreDir) $true
            $n += Copy-RebarModTree ([IO.Path]::Combine($ExeDir, "scripts")) (Get-RebarScriptsStoreDir) $true
        }
    }
    if ([IO.File]::Exists([IO.Path]::Combine($ExeDir, "rebar.exe")) -and -not (Test-RebarModsClone $ExeDir)) {
        foreach ($file in @([IO.Directory]::GetFiles($ExeDir))) {
            $leaf = [IO.Path]::GetFileName($file)
            if (Test-RebarBuildOwnedName $leaf) { continue }
            $name = $leaf
            if ($name.EndsWith(".off", [StringComparison]::OrdinalIgnoreCase)) { $name = $name.Substring(0, $name.Length - 4) }
            $ext = [IO.Path]::GetExtension($name).ToLowerInvariant()
            if (@(".dll", ".asi", ".ini", ".pak") -notcontains $ext) { continue }
            $into = $modsRoot
            if ($ext -eq ".asi") { $into = Get-RebarPluginsStoreDir }
            if (Copy-RebarModFile $file ([IO.Path]::Combine($into, $leaf)) $true) { $n++ }
        }
    }
    $besideMods = [IO.Path]::Combine($ExeDir, "mods")
    if ([IO.Directory]::Exists($besideMods)) {
        foreach ($file in @([IO.Directory]::GetFiles($besideMods))) {
            $leaf = [IO.Path]::GetFileName($file)
            $name = $leaf
            if ($name.EndsWith(".off", [StringComparison]::OrdinalIgnoreCase)) { $name = $name.Substring(0, $name.Length - 4) }
            if ((Get-RebarViseRuntimeNames) -contains $name) { continue }
            $ext = [IO.Path]::GetExtension($name).ToLowerInvariant()
            $into = $modsRoot
            if ($ext -eq ".asi") { $into = Get-RebarPluginsStoreDir }
            if (Copy-RebarModFile $file ([IO.Path]::Combine($into, $leaf)) $true) { $n++ }
        }
        foreach ($sub in @([IO.Directory]::GetDirectories($besideMods))) {
            if (Test-IsLinkedPath $sub) { continue }
            $leaf = [IO.Path]::GetFileName($sub)
            $n += Copy-RebarModTree $sub ([IO.Path]::Combine($modsRoot, $leaf)) $true
        }
    }
    $n
}

function Import-RebarModsFromLegacyFolders {
    $n = 0
    $modsRoot = Get-RebarModsRoot
    foreach ($legacy in @(
            [IO.Path]::Combine((Get-RebarHomeDir), "mods"),
            [IO.Path]::Combine([Environment]::GetFolderPath("LocalApplicationData"), "rebar\mods")
        )) {
        if ($legacy -eq "" -or -not [IO.Directory]::Exists($legacy)) { continue }
        try {
            if ([string]::Equals([IO.Path]::GetFullPath($legacy).TrimEnd('\'), [IO.Path]::GetFullPath($modsRoot).TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)) { continue }
        } catch { continue }
        foreach ($file in @([IO.Directory]::GetFiles($legacy))) {
            $dest = [IO.Path]::Combine($modsRoot, [IO.Path]::GetFileName($file))
            if (-not [IO.File]::Exists($dest) -and (Copy-RebarModFile $file $dest)) { $n++ }
        }
    }
    $n
}

function Update-RebarModManifestPaths {
    $dir = Get-ModManifestsDir
    if (-not [IO.Directory]::Exists($dir)) { return }
    $modsRoot = Get-RebarModsRoot
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter "*.json" -File -ErrorAction SilentlyContinue)) {
        try {
            $m = Read-JsonFile $f.FullName
            $changed = $false
            $files = New-Object System.Collections.Generic.List[string]
            foreach ($fp in @($m.Files)) {
                $p = [string]$fp
                if ($p -eq "") { continue }
                $mapped = $p
                $parked = $p + ".off"
                if (-not [IO.File]::Exists($p) -and -not [IO.File]::Exists($parked)) {
                    $leaf = [IO.Path]::GetFileName($p)
                    $parent = [IO.Path]::GetFileName([IO.Path]::GetDirectoryName($p))
                    $cand = ""
                    if ($parent -ieq "plugins") { $cand = [IO.Path]::Combine((Get-RebarPluginsStoreDir), $leaf) }
                    elseif ($parent -ieq "scripts") { $cand = [IO.Path]::Combine((Get-RebarScriptsStoreDir), $leaf) }
                    elseif ($parent -ieq "lib") { $cand = [IO.Path]::Combine((Get-RebarScriptsStoreDir), "lib", $leaf) }
                    elseif ($parent -ieq "profiles") { $cand = [IO.Path]::Combine((Get-RebarProfilesStoreDir), $leaf) }
                    elseif ((Get-RebarViseRuntimeNames) -contains $leaf) { $cand = [IO.Path]::Combine((Get-RebarViseStoreDir), $leaf) }
                    else { $cand = [IO.Path]::Combine($modsRoot, $leaf) }
                    if ($cand -ne "" -and ([IO.File]::Exists($cand) -or [IO.File]::Exists($cand + ".off"))) { $mapped = $cand }
                    else {
                        # An .asi mod and its .ini moved into plugins.
                        $inPlug = [IO.Path]::Combine((Get-RebarPluginsStoreDir), $leaf)
                        if ($parent -ine "plugins" -and ([IO.File]::Exists($inPlug) -or [IO.File]::Exists($inPlug + ".off"))) { $mapped = $inPlug }
                    }
                }
                if ($mapped -ne $p) { $changed = $true }
                $files.Add($mapped)
            }
            $target = [string]$m.TargetDir
            if ($target -ne "" -and -not [IO.Directory]::Exists($target)) {
                $id = [string]$m.Id
                if ($id -ieq "vise") { $target = Get-RebarViseStoreDir; $changed = $true }
                elseif ($id -ieq "vicehook") { $target = $modsRoot; $changed = $true }
            }
            $enabled = $true
            if ($null -ne $m.PSObject.Properties["Enabled"]) { $enabled = [bool]$m.Enabled }
            if ($changed) {
                $rec = [ordered]@{
                    Id = [string]$m.Id; Name = [string]$m.Name; Version = [string]$m.Version; Source = [string]$m.Source
                    InstalledAt = [string]$m.InstalledAt; TargetDir = $target; ModifiesGameDir = [bool]$m.ModifiesGameDir
                    Enabled = $enabled; Files = $files.ToArray()
                }
                Write-JsonFile $rec $f.FullName
            }
        } catch { }
    }
}

function Get-RebarFileIdentity([string]$Path) {
    # "volume:index" of a file: two names of one hard-linked file have the same identity. "" when unreadable.
    if (-not ('RebarFileId' -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.IO;
using System.Runtime.InteropServices;
public static class RebarFileId {
    [StructLayout(LayoutKind.Sequential)] struct FT { public uint L; public uint H; }
    [StructLayout(LayoutKind.Sequential)] struct BHFI { public uint Attr; public FT C; public FT A; public FT W; public uint Serial; public uint SizeH; public uint SizeL; public uint Links; public uint IndexH; public uint IndexL; }
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetFileInformationByHandle(Microsoft.Win32.SafeHandles.SafeFileHandle h, out BHFI i);
    public static string Get(string path) {
        try {
            using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)) {
                BHFI i;
                if (!GetFileInformationByHandle(fs.SafeFileHandle, out i)) { return ""; }
                return i.Serial + ":" + i.IndexH + ":" + i.IndexL;
            }
        } catch { return ""; }
    }
}
"@
    }
    if (-not [IO.File]::Exists($Path)) { return "" }
    [RebarFileId]::Get($Path)
}

function Copy-RebarModTreeMissing([string]$Source, [string]$Dest) {
    # Copies only the files $Dest lacks (never overwrites), so a folder about to be replaced by a link keeps
    # anything that only it had. Linked folders are not followed.
    if (-not [IO.Directory]::Exists($Source)) { return 0 }
    if ((Get-Command -Name Test-IsLinkedPath -CommandType Function -ErrorAction SilentlyContinue) -and (Test-IsLinkedPath $Source)) { return 0 }
    [void][IO.Directory]::CreateDirectory($Dest)
    $n = 0
    foreach ($file in @([IO.Directory]::GetFiles($Source))) {
        $to = [IO.Path]::Combine($Dest, [IO.Path]::GetFileName($file))
        if (-not [IO.File]::Exists($to) -and (Copy-RebarModFile $file $to)) { $n++ }
    }
    foreach ($dir in @([IO.Directory]::GetDirectories($Source))) {
        $n += Copy-RebarModTreeMissing $dir ([IO.Path]::Combine($Dest, [IO.Path]::GetFileName($dir)))
    }
    $n
}

function Set-RebarModFileLink([string]$Source, [string]$Dest) {
    # A VISE runtime file (xinput1_4.dll, vise_core.dll, ...) must sit beside rebar.exe for Windows to find it.
    # It is a copy of the file in Rebar\mods. An older hard link is turned into a copy of its own.
    if (-not [IO.File]::Exists($Source)) { return $false }
    if (-not (Test-RebarViseDllFile $Source)) { return $false }
    $id = Get-RebarFileIdentity $Source
    if ($id -ne "" -and [IO.File]::Exists($Dest) -and (Get-RebarFileIdentity $Dest) -eq $id) {
        try { [IO.File]::Delete($Dest) } catch { return $true }   # in use: it is the right file, leave it
    }
    Copy-RebarModFile $Source $Dest
}

function Move-RebarLooseAsiToPlugins {
    # .asi mods, and the .ini that goes with each, belong in Rebar\mods\plugins. One put loose in Rebar\mods (by
    # an older version, or by hand) is moved there. A file already in plugins is never overwritten.
    $root = Get-RebarModsRoot
    if (-not [IO.Directory]::Exists($root)) { return 0 }
    $files = @([IO.Directory]::GetFiles($root))
    $stems = @{}
    foreach ($f in $files) {
        $name = [IO.Path]::GetFileName($f)
        if ($name.EndsWith(".off", [StringComparison]::OrdinalIgnoreCase)) { $name = $name.Substring(0, $name.Length - 4) }
        if ([IO.Path]::GetExtension($name).ToLowerInvariant() -eq ".asi") { $stems[[IO.Path]::GetFileNameWithoutExtension($name).ToLowerInvariant()] = $true }
    }
    if ($stems.Count -eq 0) { return 0 }
    $plug = Get-RebarPluginsStoreDir
    $moved = 0
    foreach ($f in $files) {
        if (Test-IsLinkedPath $f) { continue }
        $leaf = [IO.Path]::GetFileName($f)
        $name = $leaf
        if ($name.EndsWith(".off", [StringComparison]::OrdinalIgnoreCase)) { $name = $name.Substring(0, $name.Length - 4) }
        $ext = [IO.Path]::GetExtension($name).ToLowerInvariant()
        $stem = [IO.Path]::GetFileNameWithoutExtension($name).ToLowerInvariant()
        $isAsi = ($ext -eq ".asi")
        $isIni = ($ext -eq ".ini" -and $leaf -ieq $name -and $stems.ContainsKey($stem))
        if (-not ($isAsi -or $isIni)) { continue }
        try {
            [void][IO.Directory]::CreateDirectory($plug)
            $dest = [IO.Path]::Combine($plug, $leaf)
            if ([IO.File]::Exists($dest)) {
                if (Test-RebarModFileSame $f $dest) { [IO.File]::Delete($f) }
            } else {
                [IO.File]::Move($f, $dest)
                $moved++
            }
            if ($isAsi) {
                $data = [IO.Path]::Combine($root, [IO.Path]::GetFileNameWithoutExtension($name))
                $dataDest = [IO.Path]::Combine($plug, [IO.Path]::GetFileNameWithoutExtension($name))
                if ([IO.Directory]::Exists($data) -and -not (Test-IsLinkedPath $data) -and -not [IO.Directory]::Exists($dataDest)) {
                    [IO.Directory]::Move($data, $dataDest)
                    $moved++
                }
            }
        } catch { }
    }
    $moved
}

function Move-RebarModFolderContents([string]$Source, [string]$Dest) {
    # Move a misplaced folder into the place the mod actually reads. A file already at the destination stays.
    if (-not [IO.Directory]::Exists($Source) -or (Test-IsLinkedPath $Source)) { return 0 }
    [void][IO.Directory]::CreateDirectory($Dest)
    $n = 0
    foreach ($file in @([IO.Directory]::GetFiles($Source, "*", [IO.SearchOption]::AllDirectories))) {
        $rel = $file.Substring($Source.TrimEnd('\').Length).TrimStart('\')
        $to = [IO.Path]::Combine($Dest, $rel)
        $dir = [IO.Path]::GetDirectoryName($to)
        if ($dir -ne "" -and -not [IO.Directory]::Exists($dir)) { [void][IO.Directory]::CreateDirectory($dir) }
        try {
            if ([IO.File]::Exists($to)) {
                if (Test-RebarModFileSame $file $to) { [IO.File]::Delete($file); $n++ }
            } else {
                [IO.File]::Move($file, $to)
                $n++
            }
        } catch { }
    }
    foreach ($d in @([IO.Directory]::GetDirectories($Source, "*", [IO.SearchOption]::AllDirectories) | Sort-Object Length -Descending)) {
        if (@([IO.Directory]::GetFileSystemEntries($d)).Count -eq 0) { try { [IO.Directory]::Delete($d) } catch { } }
    }
    if ([IO.Directory]::Exists($Source) -and @([IO.Directory]::GetFileSystemEntries($Source)).Count -eq 0) {
        try { [IO.Directory]::Delete($Source) } catch { }
    }
    $n
}

function Resolve-RebarInstalledModPath([string]$Path) {
    # Where a recorded file lives after a layout repair. "" means the file is not part of the running mod.
    if ([string]::IsNullOrWhiteSpace($Path)) { return "" }
    $root = Get-RebarModsRoot
    $full = $Path
    try { $full = [IO.Path]::GetFullPath($Path) } catch { return $Path }
    $prefix = $root.TrimEnd('\') + '\'
    if (-not $full.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { return $Path }
    $rel = $full.Substring($prefix.Length)
    $mapped = ""
    if ($rel -match '(?i)^payload\\scripts\\(.+)$') { $mapped = [IO.Path]::Combine((Get-RebarScriptsStoreDir), $Matches[1]) }
    elseif ($rel -match '(?i)^payload\\plugins\\(.+)$') { $mapped = [IO.Path]::Combine((Get-RebarPluginsStoreDir), $Matches[1]) }
    elseif ($rel -ieq "LeonidaExchange\leonida_exchange.luau") { $mapped = [IO.Path]::Combine((Get-RebarScriptsStoreDir), "leonida_exchange.luau") }
    elseif ($rel -match '(?i)^LeonidaExchange\\lib\\(.+)$') { $mapped = [IO.Path]::Combine((Get-RebarScriptsStoreDir), "lib", $Matches[1]) }
    elseif ($rel -match '(?i)^vodka-bridge\\' -or [IO.Path]::GetExtension($rel).ToLowerInvariant() -eq ".rs") { return "" }
    else {
        $top = ($rel -split '\\')[0]
        $script = [IO.Path]::Combine((Get-RebarScriptsStoreDir), ($top + ".luau"))
        if ($rel.IndexOf('\') -ge 0 -and [IO.File]::Exists($script)) {
            $mapped = [IO.Path]::Combine((Get-RebarScriptsStoreDir), $rel)
        }
    }
    if ($mapped -ne "" -and ([IO.File]::Exists($mapped) -or [IO.File]::Exists($mapped + ".off"))) { return $mapped }
    if ([IO.File]::Exists($full) -or [IO.File]::Exists($full + ".off")) { return $full }
    if ($mapped -ne "") { return $mapped }
    $full
}

function Repair-RebarInstalledModLayout {
    # Older installs left package wrappers and script folders in the mods root. Put those files where the mods read them.
    $root = Get-RebarModsRoot
    if (-not [IO.Directory]::Exists($root)) { return 0 }
    $n = 0
    $payloadScripts = [IO.Path]::Combine($root, "payload", "scripts")
    $payloadPlugins = [IO.Path]::Combine($root, "payload", "plugins")
    $n += Move-RebarModFolderContents $payloadScripts (Get-RebarScriptsStoreDir)
    $n += Move-RebarModFolderContents $payloadPlugins (Get-RebarPluginsStoreDir)
    $payload = [IO.Path]::Combine($root, "payload")
    if ([IO.Directory]::Exists($payload) -and @([IO.Directory]::GetFileSystemEntries($payload)).Count -eq 0) {
        try { [IO.Directory]::Delete($payload) } catch { }
    }
    $scripts = Get-RebarScriptsStoreDir
    $keep = @("plugins", "scripts", "profiles", "carswap", "kerosene", "phonemod-saves", "payload", "vodka-bridge", "catalog", "leonidaexchange", "vise")
    if ([IO.Directory]::Exists($scripts)) {
        foreach ($script in @([IO.Directory]::GetFiles($scripts, "*.luau"))) {
            $stem = [IO.Path]::GetFileNameWithoutExtension($script)
            if ($keep -contains $stem.ToLowerInvariant()) { continue }
            $beside = [IO.Path]::Combine($root, $stem)
            if ([IO.Directory]::Exists($beside)) {
                $n += Move-RebarModFolderContents $beside ([IO.Path]::Combine($scripts, $stem))
            }
        }
    }
    $lx = [IO.Path]::Combine($root, "LeonidaExchange")
    $lxScript = [IO.Path]::Combine($lx, "leonida_exchange.luau")
    $lxDest = [IO.Path]::Combine($scripts, "leonida_exchange.luau")
    if ([IO.File]::Exists($lxScript)) {
        try {
            [void][IO.Directory]::CreateDirectory($scripts)
            if (-not [IO.File]::Exists($lxDest)) { [IO.File]::Move($lxScript, $lxDest); $n++ }
            elseif (Test-RebarModFileSame $lxScript $lxDest) { [IO.File]::Delete($lxScript); $n++ }
        } catch { }
    }
    $n += Move-RebarModFolderContents ([IO.Path]::Combine($lx, "lib")) ([IO.Path]::Combine($scripts, "lib"))
    $bridge = [IO.Path]::Combine($root, "vodka-bridge")
    if ([IO.Directory]::Exists($bridge)) {
        $runtime = @([IO.Directory]::GetFiles($bridge, "*", [IO.SearchOption]::AllDirectories) | Where-Object { [IO.Path]::GetExtension($_).ToLowerInvariant() -ne ".rs" })
        if ($runtime.Count -eq 0) {
            try { [IO.Directory]::Delete($bridge, $true); $n++ } catch { }
        }
    }
    $catalog = [IO.Path]::Combine($root, "catalog")
    if ([IO.Directory]::Exists($catalog) -and @([IO.Directory]::GetFiles($catalog, "*", [IO.SearchOption]::AllDirectories)).Count -eq 0) {
        try { [IO.Directory]::Delete($catalog, $true) } catch { }
    }
    $rootIni = [IO.Path]::Combine($root, "pandamart.ini")
    $pluginIni = [IO.Path]::Combine((Get-RebarPluginsStoreDir), "pandamart.ini")
    if ([IO.File]::Exists($rootIni) -and [IO.File]::Exists($pluginIni)) {
        try { [IO.File]::Delete($rootIni); $n++ } catch { }
    }
    $dir = Get-ModManifestsDir
    if ([IO.Directory]::Exists($dir)) {
        foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter "*.json" -File -ErrorAction SilentlyContinue)) {
            try {
                $m = Read-JsonFile $f.FullName
                $files = New-Object System.Collections.Generic.List[string]
                $changed = $false
                foreach ($fp in @($m.Files)) {
                    $mapped = Resolve-RebarInstalledModPath ([string]$fp)
                    if ($mapped -eq "") { $changed = $true; continue }
                    if ($mapped -ne [string]$fp) { $changed = $true }
                    $files.Add($mapped)
                }
                if ($changed) {
                    $enabled = $true
                    if ($null -ne $m.PSObject.Properties["Enabled"]) { $enabled = [bool]$m.Enabled }
                    $rec = [ordered]@{
                        Id = [string]$m.Id; Name = [string]$m.Name; Version = [string]$m.Version; Source = [string]$m.Source
                        InstalledAt = [string]$m.InstalledAt; TargetDir = [string]$m.TargetDir; ModifiesGameDir = [bool]$m.ModifiesGameDir
                        Enabled = $enabled; Files = $files.ToArray()
                    }
                    Write-JsonFile $rec $f.FullName
                }
            } catch { }
        }
    }
    $n
}

function Sync-RebarManagedMods([string]$Exe = "") {
    # Keep the durable store, then put the runtime files a selected build needs beside that exe.
    # An override root is a test or a private store. Do not vacuum the real PC,
    # and do not scan the parent of a test exe: that parent is often %TEMP%.
    $isolated = [string]$env:REBAR_MODS_ROOT -ne ""
    if (-not (Update-RebarStagingLayout)) { return }
    if (-not $isolated) { [void](Import-RebarModsFromLegacyFolders) }
    [void](Clear-RebarBrokenViseDlls (Get-RebarViseStoreDir))
    $exeDir = ""
    if ($Exe -ne "" -and [IO.File]::Exists($Exe)) {
        $exeDir = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Exe))
        [void](Clear-RebarBrokenViseDlls $exeDir)
        [void](Import-RebarModsFromExeDir $exeDir)
    }
    $scanRoots = New-Object System.Collections.Generic.List[string]
    if (-not $isolated) {
        try {
            if (Get-Command -Name Get-RebarApp -CommandType Function -ErrorAction SilentlyContinue) {
                $app = Get-RebarApp
                if ($null -ne $app -and $null -ne $app.Folders -and [string]$app.Folders.Root -ne "") {
                    $scanRoots.Add([IO.Path]::Combine([string]$app.Folders.Root, "builds"))
                }
            }
        } catch { }
        $scanRoots.Add("C:\Rebar\builds")
        if ($exeDir -ne "") {
            $parent = [IO.Path]::GetDirectoryName($exeDir)
            if ($parent -ne "") { $scanRoots.Add($parent) }
        }
    }
    $seenScan = @{}
    foreach ($builds in $scanRoots) {
        if ($builds -eq "" -or -not [IO.Directory]::Exists($builds)) { continue }
        $key = $builds.ToLowerInvariant()
        if ($seenScan.ContainsKey($key)) { continue }
        $seenScan[$key] = $true
        foreach ($dir in @([IO.Directory]::GetDirectories($builds))) {
            [void](Clear-RebarBrokenViseDlls $dir)
            [void](Import-RebarModsFromExeDir $dir)
        }
    }
    foreach ($man in @(Get-InstalledModManifests)) {
        $target = [string]$man.TargetDir
        if ($target -ne "" -and $target.TrimEnd('\') -ine (Get-RebarModsRoot)) { [void](Import-RebarModsFromExeDir $target) }
    }
    [void](Move-RebarLooseAsiToPlugins)
    [void](Move-RebarLooseAsiToPlugins)
    [void](Repair-RebarInstalledModLayout)
    if (Test-RebarViseHostsViceHook) {
        # ViceHook.dll is VISE's now. A record of the standalone one would turn it off or remove it.
        $record = [IO.Path]::Combine((Get-ModManifestsDir), "vicehook.json")
        if ([IO.File]::Exists($record)) { try { [IO.File]::Delete($record) } catch { } }
    }
    Update-RebarModManifestPaths
    if ($exeDir -eq "") {
        if (Get-Command -Name Apply-RebarDisabledMods -CommandType Function -ErrorAction SilentlyContinue) { Apply-RebarDisabledMods $Exe }
        return
    }
    if (Test-RebarViseStore) {
        foreach ($name in @(Get-RebarViseRuntimeNames)) {
            [void](Set-RebarModFileLink ([IO.Path]::Combine((Get-RebarViseStoreDir), $name)) ([IO.Path]::Combine($exeDir, $name)))
        }
        $trees = @(
            @{ Store = (Get-RebarPluginsStoreDir); Dest = "plugins" }
            @{ Store = (Get-RebarProfilesStoreDir); Dest = "profiles" }
            @{ Store = (Get-RebarScriptsStoreDir); Dest = "scripts" }
        )
    } else {
        $trees = @(
            @{ Store = (Get-RebarScriptsStoreDir); Dest = "scripts" }
            @{ Store = (Get-RebarPluginsStoreDir); Dest = "plugins" }
        )
    }
    # The build folder gets its own copy of Rebar\mods\plugins, profiles and scripts. .asi mods and their .ini
    # live in plugins, in both places.
    $previous = New-Object 'System.Collections.Generic.HashSet[string]'
    $marker = Get-RebarModsCloneMarker $exeDir
    if ([IO.File]::Exists($marker)) {
        foreach ($line in @([IO.File]::ReadAllLines($marker))) { if ($line.Trim() -ne "") { [void]$previous.Add($line.Trim()) } }
    }
    $keep = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($tree in $trees) {
        [void](Sync-RebarModClone ([string]$tree.Store) ([IO.Path]::Combine($exeDir, [string]$tree.Dest)) ([string]$tree.Dest) $true $previous $keep)
    }
    # An earlier copy put loose mods in <build>\mods. Move them up before the folders are synced.
    Move-RebarLegacyBuildModsUp $exeDir
    # Any other folder a mod keeps in Rebar\mods (carswap\) is copied beside rebar.exe too.
    $handled = @("vise", "plugins", "profiles", "scripts", "mods")
    $modsRootDir = Get-RebarModsRoot
    if ([IO.Directory]::Exists($modsRootDir)) {
        foreach ($sub in @([IO.Directory]::GetDirectories($modsRootDir))) {
            $leaf = [IO.Path]::GetFileName($sub)
            if ($handled -contains $leaf.ToLowerInvariant() -or (Test-IsLinkedPath $sub)) { continue }
            [void](Sync-RebarModClone $sub ([IO.Path]::Combine($exeDir, $leaf)) $leaf $true $previous $keep)
        }
    }
    # A folder that was copied before and is gone from Rebar\mods: remove the files that were put in the build.
    $gone = @{}
    foreach ($entry in $previous) {
        $slash = $entry.IndexOf('/')
        if ($slash -le 0) { continue }
        $tag = $entry.Substring(0, $slash)
        if ($handled -contains $tag.ToLowerInvariant()) { continue }
        if ([IO.Directory]::Exists([IO.Path]::Combine($modsRootDir, $tag))) { continue }
        if (-not $gone.ContainsKey($tag)) { $gone[$tag] = New-Object System.Collections.Generic.List[string] }
        $gone[$tag].Add($entry.Substring($slash + 1))
    }
    foreach ($tag in @($gone.Keys)) {
        $copy = [IO.Path]::Combine($exeDir, $tag)
        if (-not [IO.Directory]::Exists($copy) -or (Test-IsLinkedPath $copy)) { continue }
        foreach ($rel in $gone[$tag]) {
            $p = [IO.Path]::Combine($copy, $rel)
            if ([IO.File]::Exists($p)) { try { [IO.File]::Delete($p) } catch { [void]$keep.Add("$tag/$rel") } }
        }
        foreach ($d in @([IO.Directory]::GetDirectories($copy, "*", [IO.SearchOption]::AllDirectories) | Sort-Object Length -Descending)) {
            if (@([IO.Directory]::GetFileSystemEntries($d)).Count -eq 0) { try { [IO.Directory]::Delete($d) } catch { } }
        }
        if (@([IO.Directory]::GetFileSystemEntries($copy)).Count -eq 0) { try { [IO.Directory]::Delete($copy) } catch { } }
    }
    # Loose files from Rebar\mods sit directly in the build folder, the same way they sit in Rebar\mods.
    $buildSkip = @(Get-RebarBuildOwnedNames)
    if ([IO.Directory]::Exists($modsRootDir)) {
        [void](Sync-RebarModClone $modsRootDir $exeDir "root" $false $previous $keep $buildSkip -BuildRoot)
    }
    Clear-RebarLegacyBuildMods $exeDir
    try { [IO.File]::WriteAllLines($marker, [string[]]@($keep | Sort-Object)) } catch { }
    if (Get-Command -Name Apply-RebarDisabledMods -CommandType Function -ErrorAction SilentlyContinue) {
        Apply-RebarDisabledMods $Exe
    }
}

function Remove-RebarViseStore {
    $removed = 0
    # VISE shares the root with every other mod: only its own files go.
    foreach ($name in @(Get-RebarViseRuntimeNames)) {
        $file = [IO.Path]::Combine((Get-RebarViseStoreDir), $name)
        foreach ($cand in @($file, "$file.off")) {
            if ([IO.File]::Exists($cand)) { try { [IO.File]::Delete($cand); $removed++ } catch { } }
        }
    }
    foreach ($dir in @((Get-RebarProfilesStoreDir))) {
        if (-not [IO.Directory]::Exists($dir)) { continue }
        try { [IO.Directory]::Delete($dir, $true); $removed++ } catch { }
    }
    $plug = Get-RebarPluginsStoreDir
    if ([IO.Directory]::Exists($plug)) {
        foreach ($file in @([IO.Directory]::GetFiles($plug))) {
            if (-not (Test-ViseRuntimePluginName $file)) { continue }
            foreach ($cand in @($file, "$file.off")) {
                if ([IO.File]::Exists($cand)) { try { [IO.File]::Delete($cand); $removed++ } catch { } }
            }
        }
    }
    $lib = [IO.Path]::Combine((Get-RebarScriptsStoreDir), "lib")
    if ([IO.Directory]::Exists($lib)) { try { [IO.Directory]::Delete($lib, $true); $removed++ } catch { } }
    $removed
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
    $enabled = $true
    if ([IO.File]::Exists($path)) {
        try {
            $prev = Read-JsonFile $path
            if ($null -ne $prev.PSObject.Properties["Enabled"]) { $enabled = [bool]$prev.Enabled }
        } catch { }
    }
    $rec = [ordered]@{
        Id              = $Id
        Name            = $Name
        Version         = $Version
        Source          = $Source
        InstalledAt     = (Get-Date).ToString("o")
        TargetDir       = $TargetDir
        ModifiesGameDir = $ModifiesGameDir
        Enabled         = $enabled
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

function Test-ModManifestFilesPresent($Manifest) {
    if ($null -eq $Manifest) { return $false }
    foreach ($fp in @($Manifest.Files)) {
        $p = [string]$fp
        if ($p -ne "" -and ([IO.File]::Exists($p) -or [IO.File]::Exists($p + ".off"))) { return $true }
    }
    return $false
}

function Test-CatalogModInstalled($App, [string]$Id) {
    $idLower = ([string]$Id).ToLowerInvariant()
    $exe = ""
    if ($null -ne $App -and $null -ne $App.Settings) { $exe = [string]$App.Settings.Exe }
    if ($idLower -eq "vise") { return [bool](Get-ModPrerequisitesStatus $exe).ViseInstalled }
    if ($idLower -eq "gta-vi-rich-presence") { return [bool](Get-GtaViRichPresenceStatus $exe).Installed }
    if ($idLower -eq "vicehook") { return [bool](Get-ModPrerequisitesStatus $exe).ViceHookReady }
    $safeId = ($Id -replace '[^A-Za-z0-9._-]', '_').ToLowerInvariant()
    $path = [IO.Path]::Combine((Get-ModManifestsDir), "$safeId.json")
    if (-not [IO.File]::Exists($path)) { return $false }
    try { return (Test-ModManifestFilesPresent (Read-JsonFile $path)) } catch { return $false }
}

function Get-InstalledModManifest([string]$Id) {
    $safeId = ($Id -replace '[^A-Za-z0-9._-]', '_').ToLowerInvariant()
    $path = [IO.Path]::Combine((Get-ModManifestsDir), "$safeId.json")
    if (-not [IO.File]::Exists($path)) { return $null }
    try { return (Read-JsonFile $path) } catch { return $null }
}

function Get-AppSelectedExe($App) {
    if ($null -eq $App -or $null -eq $App.Settings) { return "" }
    [string]$App.Settings.Exe
}

function Get-AppExtraModsDir($App) {
    if ($null -eq $App -or $null -eq $App.Settings) { return "" }
    if ($App.Settings -is [System.Collections.IDictionary]) {
        if ($App.Settings.Contains("ModsDir")) { return [string]$App.Settings.ModsDir }
        return ""
    }
    if ($null -ne $App.Settings.PSObject.Properties["ModsDir"]) { return [string]$App.Settings.ModsDir }
    ""
}

function Test-ViseRuntimePluginName([string]$Name) {
    $leaf = [IO.Path]::GetFileName([string]$Name)
    if ($leaf.EndsWith(".off", [StringComparison]::OrdinalIgnoreCase)) { $leaf = $leaf.Substring(0, $leaf.Length - 4) }
    $leaf -match '(?i)^vise-[^\\/]+\.(asi|dll)$'
}

function New-ManagedInstalledMod([string]$Id, [string]$Name, [string]$Version, [string]$Detail, [string]$IniPath = "") {
    [pscustomobject]@{
        Kind       = "managed"
        Id         = $Id
        Name       = $Name
        Version    = $Version
        Detail     = $Detail
        Enabled    = $(if (Get-Command -Name Test-ManagedModEnabled -CommandType Function -ErrorAction SilentlyContinue) { Test-ManagedModEnabled $Id } else { $true })
        CanToggle  = $true
        Path       = ""
        Folder     = $Detail
        Size       = 0L
        Shadowed   = $false
        Duplicate  = $false
        ManifestId = $Id
        IniPath    = $IniPath
    }
}

function Add-ManagedFilePaths($Set, $Manifest) {
    if ($null -eq $Manifest) { return }
    foreach ($fp in @($Manifest.Files)) {
        $p = [string]$fp
        if ($p -eq "") { continue }
        try { $full = [IO.Path]::GetFullPath($p) } catch { $full = $p }
        $Set[$full.ToLowerInvariant()] = $true
        $Set[($full + ".off").ToLowerInvariant()] = $true
    }
}

function Get-InstalledModsPageEntries($App) {
    # Installed Mods is the managed installs (VISE, Rich Presence, catalog mods) plus
    # user mod files. VISE's own plugins\ contents are part of VISE, not separate mods.
    $exe = Get-AppSelectedExe $App
    $extra = Get-AppExtraModsDir $App
    $prereq = Get-ModPrerequisitesStatus $exe
    $rpc = Get-GtaViRichPresenceStatus $exe
    $list = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    $owned = @{}

    $addManaged = {
        param($Id, $Name, $Version, $Detail, $IniPath)
        $key = ([string]$Id).ToLowerInvariant()
        if ($key -eq "" -or $seen.ContainsKey($key)) { return }
        $seen[$key] = $true
        $list.Add((New-ManagedInstalledMod $Id $Name $Version $Detail $IniPath))
        Add-ManagedFilePaths $owned (Get-InstalledModManifest $Id)
    }

    if ([bool]$prereq.ViseInstalled) {
        $man = Get-InstalledModManifest "vise"
        $ver = if ($null -ne $man) { [string]$man.Version } else { "" }
        $ini = [IO.Path]::Combine((Get-RebarViseStoreDir), "vise.ini")
        if (-not [IO.File]::Exists($ini) -and [string]$prereq.ExeDir -ne "") { $ini = [IO.Path]::Combine([string]$prereq.ExeDir, "vise.ini") }
        if ($ini -ne "" -and -not [IO.File]::Exists($ini)) { $ini = "" }
        $viseDetail = Get-RebarModsRoot
        & $addManaged "vise" "VISE Plugin Loader" $ver $viseDetail $ini
        foreach ($base in @((Get-RebarViseStoreDir), [string]$prereq.ExeDir)) {
            if ([string]$base -eq "") { continue }
            foreach ($rel in @("xinput1_4.dll", "vise_core.dll", "ViceHook.dll", "vise.ini", "vise-bundle.json")) {
                $owned[([IO.Path]::Combine($base, $rel)).ToLowerInvariant()] = $true
            }
        }
        foreach ($plug in @((Get-RebarPluginsStoreDir), $(if ([string]$prereq.ExeDir -ne "") { [IO.Path]::Combine([string]$prereq.ExeDir, "plugins") } else { "" }))) {
            if ($plug -eq "" -or -not [IO.Directory]::Exists($plug)) { continue }
            foreach ($file in @([IO.Directory]::GetFiles($plug))) {
                if (Test-ViseRuntimePluginName $file) { $owned[$file.ToLowerInvariant()] = $true }
            }
        }
    }
    # VISE's own ViceHook.dll is part of VISE, not a separate mod.
    if ([bool]$prereq.ViceHookReady -and -not (Test-RebarViseHostsViceHook)) {
        $man = Get-InstalledModManifest "vicehook"
        $ver = if ($null -ne $man) { [string]$man.Version } else { "" }
        $detail = [string]$prereq.ModsDir
        & $addManaged "vicehook" "ViceHook ASI Loader" $ver $detail ""
    }
    if ([bool]$rpc.Installed) {
        $man = Get-InstalledModManifest "gta-vi-rich-presence"
        $ver = if ($null -ne $man) { [string]$man.Version } else { "" }
        & $addManaged "gta-vi-rich-presence" "GTA VI Rich Presence" $ver ([string]$rpc.HomeDir) ""
        $owned[([IO.Path]::Combine((Get-RebarScriptsStoreDir), "discord_rpc.luau")).ToLowerInvariant()] = $true
        if ([string]$prereq.ScriptsDir -ne "") {
            $owned[([IO.Path]::Combine([string]$prereq.ScriptsDir, "discord_rpc.luau")).ToLowerInvariant()] = $true
        }
    }
    foreach ($man in @(Get-InstalledModManifests)) {
        $id = [string]$man.Id
        if ($id -eq "") { continue }
        if (-not (Test-CatalogModInstalled $App $id)) { continue }
        $name = if ([string]$man.Name -ne "") { [string]$man.Name } else { $id }
        & $addManaged $id $name ([string]$man.Version) ([string]$man.TargetDir) ""
    }

    $nativeFolders = @(Get-ModFolders $exe "" $extra)
    foreach ($m in @(Get-ModEntries $nativeFolders)) {
        $pathKey = ([string]$m.Path).ToLowerInvariant()
        $leaf = ([string]$m.Name).ToLowerInvariant()
        if ($owned.ContainsKey($pathKey)) { continue }
        if ($leaf -eq "vicehook.dll") { continue }
        $list.Add([pscustomobject]@{
            Kind = "file"; Id = ""; Name = [string]$m.Name; Version = ""; Detail = ""
            Enabled = [bool]$m.Enabled; CanToggle = $true; Path = [string]$m.Path
            Folder = [string]$m.Folder; Size = [long]$m.Size; Shadowed = [bool]$m.Shadowed
            Duplicate = [bool]$m.Duplicate; ManifestId = ""; IniPath = ""
        })
    }

    $pluginDirs = New-Object System.Collections.Generic.List[string]
    if ([IO.Directory]::Exists((Get-RebarPluginsStoreDir))) { $pluginDirs.Add((Get-RebarPluginsStoreDir)) }
    if ([string]$prereq.PluginsDir -ne "" -and [IO.Directory]::Exists([string]$prereq.PluginsDir)) {
        $exePlug = [IO.Path]::GetFullPath([string]$prereq.PluginsDir).TrimEnd('\')
        $storePlug = ""
        try { $storePlug = [IO.Path]::GetFullPath((Get-RebarPluginsStoreDir)).TrimEnd('\') } catch { }
        if (-not [string]::Equals($exePlug, $storePlug, [StringComparison]::OrdinalIgnoreCase)) { $pluginDirs.Add([string]$prereq.PluginsDir) }
    }
    $seenPlugins = @{}
    foreach ($plugPath in $pluginDirs) {
        $plugFolder = [pscustomobject]@{ Path = $plugPath; Label = "VISE plugins"; Exists = $true }
        foreach ($m in @(Get-ModEntries @($plugFolder))) {
            $pathKey = ([string]$m.Path).ToLowerInvariant()
            $nameKey = ([string]$m.Name).ToLowerInvariant()
            if ($owned.ContainsKey($pathKey)) { continue }
            if ([bool]$prereq.ViseInstalled -and (Test-ViseRuntimePluginName $m.Name)) { continue }
            if ($seenPlugins.ContainsKey($nameKey)) { continue }
            $seenPlugins[$nameKey] = $true
            $list.Add([pscustomobject]@{
                Kind = "file"; Id = ""; Name = [string]$m.Name; Version = ""; Detail = ""
                Enabled = [bool]$m.Enabled; CanToggle = $true; Path = [string]$m.Path
                Folder = [string]$m.Folder; Size = [long]$m.Size; Shadowed = [bool]$m.Shadowed
                Duplicate = [bool]$m.Duplicate; ManifestId = ""; IniPath = ""
            })
        }
    }
    $built = $list.ToArray()
    if (Get-Command -Name Add-InstalledModConfigPaths -CommandType Function -ErrorAction SilentlyContinue) {
        $built = @(Add-InstalledModConfigPaths $App $built)
    }
    $built
}

function Get-RebarFriendlyName([string]$Name) {
    # community-hook.asi reads as Community Hook. The file name stays on the entry for installs and tests.
    $leaf = [IO.Path]::GetFileName(([string]$Name -replace '\.off$', ''))
    $stem = [IO.Path]::GetFileNameWithoutExtension($leaf)
    if ($stem -eq "") { $stem = $leaf }
    $words = @($stem -split '[-_.\s]+' | Where-Object { $_ -ne "" })
    if ($words.Count -eq 0) { return $leaf }
    (@($words | ForEach-Object {
        if ($_.Length -eq 1) { $_.ToUpperInvariant() }
        else { $_.Substring(0, 1).ToUpperInvariant() + $_.Substring(1) }
    }) -join " ")
}

function Get-InstalledModsPageSummary($Entries, [bool]$NoMods) {
    $all = @($Entries)
    $skip = " All mods are currently disabled."
    if ($all.Count -eq 0) { return $(if ($NoMods) { "No mods installed." + $skip } else { "No mods installed." }) }
    $text = "$($all.Count) installed."
    if ($NoMods) { $text += $skip }
    $text
}

function Remove-ViseRuntimeFiles([string]$ExeDir) {
    if ([string]::IsNullOrWhiteSpace($ExeDir) -or -not [IO.Directory]::Exists($ExeDir)) { return 0 }
    $removed = 0
    $paths = New-Object System.Collections.Generic.List[string]
    foreach ($rel in @("xinput1_4.dll", "vise_core.dll", "ViceHook.dll", "vise.ini", "vise-bundle.json")) {
        $paths.Add([IO.Path]::Combine($ExeDir, $rel))
    }
    $plug = [IO.Path]::Combine($ExeDir, "plugins")
    if ([IO.Directory]::Exists($plug)) {
        foreach ($file in @([IO.Directory]::GetFiles($plug))) {
            if (Test-ViseRuntimePluginName $file) { $paths.Add($file) }
        }
    }
    foreach ($p in $paths) {
        foreach ($cand in @($p, "$p.off")) {
            if ([IO.File]::Exists($cand)) {
                try { [IO.File]::Delete($cand); $removed++ } catch { }
            }
        }
    }
    $removed
}

function Uninstall-ManagedMod([string]$Id, [string]$Exe = "", [string]$GameDir = "") {
    if ($Id -ieq "gta-vi-rich-presence") { return (Uninstall-GtaViRichPresence) }
    $n = Remove-InstalledModByManifest $Id $GameDir
    if ($Id -ieq "vise") {
        $n += Remove-RebarViseStore
        $exeDir = if ($Exe -ne "" -and [IO.File]::Exists($Exe)) { [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Exe)) } else { "" }
        if ($exeDir -ne "") { $n += Remove-ViseRuntimeFiles $exeDir }
    }
    $n
}

function Get-ModPrerequisitesStatus([string]$Exe) {
    $exeDir = if ($Exe -ne "" -and [IO.File]::Exists($Exe)) { [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Exe)) } else { "" }
    $modsDir = Get-RebarModsRoot
    $viseStore = Get-RebarViseStoreDir
    $storeVise = Test-RebarViseStore
    $viseXinput = if ($exeDir -ne "") { Test-RebarViseFilePresent ([IO.Path]::Combine($exeDir, "xinput1_4.dll")) } else { $false }
    $viseCore = if ($exeDir -ne "") { Test-RebarViseFilePresent ([IO.Path]::Combine($exeDir, "vise_core.dll")) } else { $false }
    $exeVise = $viseXinput -and $viseCore
    $viceHook = ([IO.File]::Exists([IO.Path]::Combine($modsDir, "ViceHook.dll"))) -or ([IO.File]::Exists([IO.Path]::Combine($modsDir, "ViceHook.dll.off"))) -or
        ([IO.File]::Exists([IO.Path]::Combine($viseStore, "ViceHook.dll"))) -or ([IO.File]::Exists([IO.Path]::Combine($viseStore, "ViceHook.dll.off"))) -or
        ($exeDir -ne "" -and (([IO.File]::Exists([IO.Path]::Combine($exeDir, "mods", "ViceHook.dll"))) -or ([IO.File]::Exists([IO.Path]::Combine($exeDir, "mods", "ViceHook.dll.off"))))) -or
        ($exeDir -ne "" -and (([IO.File]::Exists([IO.Path]::Combine($exeDir, "ViceHook.dll"))) -or ([IO.File]::Exists([IO.Path]::Combine($exeDir, "ViceHook.dll.off")))))
    $proxyConflict = ($exeDir -ne "" -and (Test-Pe64Binary ([IO.Path]::Combine($exeDir, "xinput1_4.dll")))) -and (-not $viseCore) -and (-not $storeVise)
    $pluginsDir = Get-RebarPluginsStoreDir
    if (-not [IO.Directory]::Exists($pluginsDir) -and $exeDir -ne "") { $pluginsDir = [IO.Path]::Combine($exeDir, "plugins") }
    $scriptsDir = Get-RebarScriptsStoreDir
    if (-not [IO.Directory]::Exists($scriptsDir) -and $exeDir -ne "") { $scriptsDir = [IO.Path]::Combine($exeDir, "scripts") }
    [pscustomobject]@{
        ExeDir        = $exeDir
        ModsDir       = $modsDir
        ViseInstalled = ($storeVise -or $exeVise)
        ViceHookReady = $viceHook
        ProxyConflict = $proxyConflict
        PluginsDir    = $pluginsDir
        ScriptsDir    = $scriptsDir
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

function Get-ViseWindowsRunnerAsset($Release) {
    # VISE publishes the Developer SDK and the Kelvaroq zip before the Windows runner bundle.
    # Only the runner bundle contains xinput1_4.dll and vise_core.dll.
    foreach ($a in @(Get-CatalogProp $Release "assets" @())) {
        $nm = [string](Get-CatalogProp $a "name" "")
        if ($nm -match '(?i)^VISE-Runner-Bundle-.+-windows-x64\.zip$') { return $a }
    }
    $null
}

function Get-ViseBundleRelativePath([string]$EntryName) {
    $norm = ([string]$EntryName).Replace('/', '\').TrimStart('\')
    if ($norm -match '(?i)^VISE-Runner-Bundle-[^\\]+\\(.+)$') { return $Matches[1] }
    $norm
}

function Test-ViseRuntimeRelativePath([string]$RelativePath) {
    $rel = ([string]$RelativePath).Replace('/', '\')
    if ($rel -match '(?i)^plugins\\\.disabled\\') { return $false }
    if ($rel -match '(?i)^(xinput1_4\.dll|vise_core\.dll|ViceHook\.dll|vise\.ini|vise-bundle\.json)$') { return $true }
    if ($rel -match '(?i)^plugins\\') { return $true }
    if ($rel -match '(?i)^profiles\\') { return $true }
    if ($rel -match '(?i)^scripts\\lib\\') { return $true }
    $false
}

function Install-ViseFromBundle([string]$PackagePath, [string]$ExePath, [string]$Version = "", [switch]$SkipSync) {
    if (-not [IO.File]::Exists($PackagePath)) { throw "VISE package not found." }
    if ([string]::IsNullOrWhiteSpace($ExePath) -or -not [IO.File]::Exists($ExePath)) {
        throw "Select a Rebar build first so VISE knows where to install."
    }
    if (-not (Update-RebarStagingLayout)) { throw "Close the game before installing VISE." }
    $exeDir = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($ExePath))
    $viseStore = Get-RebarViseStoreDir
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [System.IO.Compression.ZipFile]::OpenRead($PackagePath)
    $stage = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-vise-stage-" + [Guid]::NewGuid().ToString("N"))
    [void][IO.Directory]::CreateDirectory($stage)
    $installed = New-Object System.Collections.Generic.List[string]
    try {
        foreach ($entry in $zip.Entries) {
            if ([string]::IsNullOrEmpty($entry.Name)) { continue }
            if (-not (Test-SafeZipEntryName $entry.FullName $true)) { continue }
            $rel = Get-ViseBundleRelativePath $entry.FullName
            if (-not (Test-ViseRuntimeRelativePath $rel)) { continue }
            $tmpOut = [IO.Path]::Combine($stage, ([Guid]::NewGuid().ToString("N") + "-" + $entry.Name))
            [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $tmpOut, $true)
            $ext = [IO.Path]::GetExtension($entry.Name).ToLowerInvariant()
            if (($ext -eq ".dll" -or $ext -eq ".asi") -and -not (Test-Pe64Binary $tmpOut)) { continue }
            $dest = if ($rel -match '(?i)^(xinput1_4\.dll|vise_core\.dll|ViceHook\.dll|vise\.ini|vise-bundle\.json)$') {
                [IO.Path]::Combine($viseStore, $rel)
            } elseif ($rel -match '(?i)^plugins\\(.+)$') {
                [IO.Path]::Combine((Get-RebarPluginsStoreDir), $Matches[1])
            } elseif ($rel -match '(?i)^profiles\\(.+)$') {
                [IO.Path]::Combine((Get-RebarProfilesStoreDir), $Matches[1])
            } elseif ($rel -match '(?i)^scripts\\(.+)$') {
                [IO.Path]::Combine((Get-RebarScriptsStoreDir), $Matches[1])
            } else {
                [IO.Path]::Combine($viseStore, $rel)
            }
            if (-not (Copy-RebarModFile $tmpOut $dest)) { throw "Could not write $dest." }
            $installed.Add($dest)
        }
    } finally {
        $zip.Dispose()
        try { [IO.Directory]::Delete($stage, $true) } catch { }
    }
    [void][IO.Directory]::CreateDirectory((Get-RebarPluginsStoreDir))
    [void][IO.Directory]::CreateDirectory((Get-RebarScriptsStoreDir))
    $core = [IO.Path]::Combine($viseStore, "vise_core.dll")
    $xinput = [IO.Path]::Combine($viseStore, "xinput1_4.dll")
    $luau = [IO.Path]::Combine((Get-RebarPluginsStoreDir), "vise-luau.asi")
    if (-not [IO.File]::Exists($core) -or -not [IO.File]::Exists($xinput)) {
        throw "Could not find VISE binaries inside the downloaded bundle."
    }
    if (-not [IO.File]::Exists($luau)) { throw "The VISE runner bundle did not contain plugins\vise-luau.asi." }
    [void](Save-ModManifest "vise" "VISE Plugin Loader" $Version "prerequisite" $installed.ToArray() $viseStore $false)
    # An update writes the store first. The sync after the batch puts those files beside the build.
    if (-not $SkipSync) { Sync-RebarManagedMods $ExePath }
    [pscustomobject]@{ AlreadyInstalled = $false; Version = $Version; Files = $installed.ToArray() }
}

function Install-VisePrerequisite([string]$ExePath, [switch]$SkipSync) {
    if ([string]::IsNullOrWhiteSpace($ExePath) -or -not [IO.File]::Exists($ExePath)) {
        throw "Select a Rebar build first so VISE knows where to install."
    }
    $exeDir = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($ExePath))
    [void](Clear-RebarBrokenViseDlls $exeDir)
    [void](Clear-RebarBrokenViseDlls (Get-RebarViseStoreDir))
    $st = Get-ModPrerequisitesStatus $ExePath
    if ($st.ViseInstalled) {
        # A catalog install copies the new mod afterward, and the background sync
        # puts that mod beside the build.
        if (-not $SkipSync) { Sync-RebarManagedMods $ExePath }
        return [pscustomobject]@{ AlreadyInstalled = $true; Version = "installed"; Files = @() }
    }
    if ($st.ProxyConflict) { throw "Another xinput1_4.dll already exists beside rebar.exe. Remove it before installing VISE." }

    $ua = @{ "User-Agent" = (Get-RebarUpdateUserAgent); "Accept" = "application/vnd.github+json" }
    $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/letilav0/VISE/releases/latest" -Headers $ua -TimeoutSec 20 -ErrorAction Stop
    $tag = [string](Get-CatalogProp $rel "tag_name" "latest")
    $asset = Get-ViseWindowsRunnerAsset $rel
    if ($null -eq $asset) { throw "No Windows VISE runner bundle found in the latest release." }
    $url = [string](Get-CatalogProp $asset "browser_download_url" "")
    $digest = [string](Get-CatalogProp $asset "digest" "")
    $sha = if ($digest -match '(?i)^sha256:([0-9a-f]{64})$') { $Matches[1].ToLowerInvariant() } else { "" }

    $tmp = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-vise-" + [Guid]::NewGuid().ToString("N") + ".zip")
    try {
        Invoke-WebRequest -Uri $url -OutFile $tmp -Headers @{ "User-Agent" = (Get-RebarUpdateUserAgent) } -UseBasicParsing -TimeoutSec 120 -ErrorAction Stop
        if ($sha -ne "") {
            $actual = Get-RebarFileSha256 $tmp
            if (-not $actual.Equals($sha, [StringComparison]::OrdinalIgnoreCase)) { throw "SHA-256 mismatch for VISE bundle." }
        }
        return (Install-ViseFromBundle $tmp $ExePath $tag)
    } finally {
        if ([IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } }
    }
}

function Install-ViceHookPrerequisite([string]$TargetModsDir, [bool]$Force = $false) {
    if ([string]::IsNullOrWhiteSpace($TargetModsDir)) {
        $TargetModsDir = Get-RebarModsRoot
    }
    if (-not (Update-RebarStagingLayout)) { throw "Close the game before installing ViceHook." }
    if (Test-RebarViseHostsViceHook) {
        return [pscustomobject]@{ AlreadyInstalled = $true; Version = "installed"; Files = @([IO.Path]::Combine((Get-RebarViseStoreDir), "ViceHook.dll")) }
    }
    $existing = [IO.Path]::Combine($TargetModsDir, "ViceHook.dll")
    if (-not $Force -and ([IO.File]::Exists($existing) -or [IO.File]::Exists($existing + ".off"))) {
        $have = if ([IO.File]::Exists($existing)) { $existing } else { $existing + ".off" }
        return [pscustomobject]@{ AlreadyInstalled = $true; Version = "installed"; Files = @($have) }
    }
    # Kerosene larp releases ship the verified ViceHook.dll alongside Kerosene.asi
    $ua = @{ "User-Agent" = (Get-RebarUpdateUserAgent); "Accept" = "application/vnd.github+json" }
    $rels = $null
    # Assign first: wrapping the call in @() would nest the whole JSON array as a single element.
    try { $rels = Invoke-RestMethod -Uri "https://api.github.com/repos/ACDevkit/Kerosene/releases?per_page=10" -Headers $ua -TimeoutSec 20 -ErrorAction Stop }
    catch { $rels = Invoke-RestMethod -Uri "https://git.kerosene.gg/api/v1/repos/ACDevKit/Kerosene/releases?limit=10" -Headers $ua -TimeoutSec 20 -ErrorAction Stop }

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
            Id = "gta-vi-rich-presence"; Name = "GTA VI Rich Presence"; Repo = "michaelpopi1/GTA-VI-Rich-Presence"
            Host = "github.com"; ApiType = "github"; AssetPattern = '(?i)^gta6-discord-rpc-windows-x64\.zip$'
            Prereq = "vise"; Category = "Other"; TargetKind = "discord-rpc"; ModifiesGameDir = $false; LocksWeatherFix = $false
            Summary = "Live Discord Rich Presence from PortWatch. Needs VISE for location, vehicles, and radio. Auto-installs VISE."
        }
        [pscustomobject]@{
            Id = "truekeys"; Name = "TrueKeys"; Repo = "FiveNine/truekeys"
            Host = "github.com"; ApiType = "github"; AssetPattern = '(?i)\.zip$'
            Prereq = "none"; Category = "Fixes"; TargetKind = "gamedir"; ModifiesGameDir = $true; LocksWeatherFix = $false
            Summary = "Native keyboard and mouse input hook with PC button prompts. Modifies your game folder (opt-in)."
        }
    )
}

function Get-CommunityModsCatalog {
    # Always-listed community installs. These stay on the Community filter even when the live lists are offline.
    @(
        [pscustomobject]@{
            Id = "robbery-partner"; Name = "Robbery Partner"; Repo = "UncleTyrone/robbery-partner"
            Host = "github.com"; ApiType = "github"; AssetPattern = '(?i)^robbery_partner\.luau$'
            Prereq = "vise"; Category = "Fun"; TargetKind = "mods"; ModifiesGameDir = $false; LocksWeatherFix = $false
            Version = "v0.1.0"; ForkOf = ""; ForkOfName = ""; Recommended = $false
            Summary = "Jason or Lucia help with a robbery after you start it, pick up loose loot, stow bags, and match your weapon wheel. Auto-installs VISE."
        }
        [pscustomobject]@{
            Id = "eq-transmission-control-fork"; Name = "Eq Transmission Control"; Repo = "UncleTyrone/Eq-Transmission-control"
            Host = "github.com"; ApiType = "github"; AssetPattern = '(?i)^ManualTransmission\.asi$'
            Prereq = "vise"; Category = "Fun"; TargetKind = "plugins"; ModifiesGameDir = $false; LocksWeatherFix = $false
            Version = "v0.2.0"; ForkOf = "MonolithBI/Eq-Transmission-control"; ForkOfName = "Eq Transmission Control"; Recommended = $true
            Summary = "Fork of Eq Transmission Control by MonolithBI. Recommended over the original. Manual gearbox plugin with a rev counter. Auto-installs VISE."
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

function Test-UnifiedModsCatalogDuplicate($List, [string]$Repo, [string]$Name, [string]$ForkOf = "") {
    # Same repo is always a duplicate. The same display name is a duplicate unless one entry is a fork of the other.
    $rk = ([string]$Repo).ToLowerInvariant()
    $nk = (([string]$Name -replace '[^A-Za-z0-9]', '').ToLowerInvariant())
    $fk = ([string]$ForkOf).ToLowerInvariant()
    if ($null -eq $List) { return $false }
    foreach ($e in $List) {
        $erk = ([string]$e.Repo).ToLowerInvariant()
        if ($rk -ne "" -and $erk -eq $rk) { return $true }
        $enk = (([string]$e.Name -replace '[^A-Za-z0-9]', '').ToLowerInvariant())
        if ($nk -eq "" -or $enk -ne $nk) { continue }
        $efk = ([string](Get-CatalogProp $e "ForkOf" "")).ToLowerInvariant()
        if ($fk -ne "" -and $erk -eq $fk) { continue }
        if ($efk -ne "" -and $rk -ne "" -and $efk -eq $rk) { continue }
        return $true
    }
    $false
}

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
            ForkOf          = ""
            ForkOfName      = ""
            Recommended     = $false
        }
        $list.Add($item)
        if ($rk -ne "") { $byRepo[$rk] = $true }
        if ($nk -ne "") { $byName[$nk] = $true }
    }

    # 2. Community catalog (always listed, including offline)
    foreach ($cm in @(Get-CommunityModsCatalog)) {
        $rk = ([string]$cm.Repo).ToLowerInvariant()
        $nk = (($cm.Name -replace '[^A-Za-z0-9]', '').ToLowerInvariant())
        $forkOf = [string](Get-CatalogProp $cm "ForkOf" "")
        if (Test-UnifiedModsCatalogDuplicate $list $cm.Repo $cm.Name $forkOf) { continue }
        $item = [pscustomobject]@{
            Id              = $cm.Id
            Name            = $cm.Name
            Repo            = $cm.Repo
            Host            = $cm.Host
            ApiType         = $cm.ApiType
            AssetPattern    = $cm.AssetPattern
            Source          = "community"
            SourceLabel     = "Community"
            Featured        = $false
            Category        = (Normalize-ModCategory $cm.Category)
            Summary         = $cm.Summary
            Version         = [string](Get-CatalogProp $cm "Version" "")
            Likes           = 0
            Verified        = $false
            VerifiedLabel   = ""
            Prereq          = $cm.Prereq
            TargetKind      = $cm.TargetKind
            ModifiesGameDir = [bool]$cm.ModifiesGameDir
            LocksWeatherFix = [bool]$cm.LocksWeatherFix
            InstallKind     = "direct"
            ProjectUrl      = "https://$($cm.Host)/$($cm.Repo)"
            WpId            = 0
            ForkOf          = $forkOf
            ForkOfName      = [string](Get-CatalogProp $cm "ForkOfName" "")
            Recommended     = [bool](Get-CatalogProp $cm "Recommended" $false)
        }
        $list.Add($item)
        if ($rk -ne "") { $byRepo[$rk] = $true }
        if ($nk -ne "") { $byName[$nk] = $true }
    }

    # 3. PortWatch VI Live Mods (deduplicated against Curated and the community catalog)
    if ($null -ne $PortwatchCatalog) {
        foreach ($pm in @($PortwatchCatalog.Mods)) {
            if ([string]$pm.Category -ieq "launchers") { continue }
            $rk = ([string]$pm.Repo).ToLowerInvariant()
            $nk = (($pm.Name -replace '[^A-Za-z0-9]', '').ToLowerInvariant())
            if (Test-UnifiedModsCatalogDuplicate $list $pm.Repo $pm.Name "") { continue }
            $item = [pscustomobject]@{
                Id              = $pm.Id
                Name            = $pm.Name
                Repo            = $pm.Repo
                Host            = $pm.Host
                ApiType         = $(switch ([string]$pm.Host) { "github.com" { "github" } "gitlab.com" { "gitlab" } "codeberg.org" { "gitea" } "codefloe.com" { "gitea" } default { "external" } })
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
                InstallKind     = $(if ([bool]$pm.CanInstall -or @("gitlab.com","codeberg.org","codefloe.com") -contains [string]$pm.Host) { "direct" } else { "browser-watch" })
                ProjectUrl      = [string]$pm.ProjectUrl
                WpId            = 0
                ForkOf          = ""
                ForkOfName      = ""
                Recommended     = $false
            }
            $list.Add($item)
            if ($rk -ne "") { $byRepo[$rk] = $true }
            if ($nk -ne "") { $byName[$nk] = $true }
        }
    }

    # 4. gta6-mods.fr Community Mods (deduplicated against Curated, the community catalog, and PortWatch)
    foreach ($gm in @($Gta6Mods)) {
        if ($null -eq $gm) { continue }
        $rk = ([string]$gm.Repo).ToLowerInvariant()
        $nk = (($gm.Name -replace '[^A-Za-z0-9]', '').ToLowerInvariant())
        if (Test-UnifiedModsCatalogDuplicate $list $gm.Repo $gm.Name "") { continue }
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
            ForkOf          = ""
            ForkOfName      = ""
            Recommended     = $false
        }
        $list.Add($item)
        if ($rk -ne "") { $byRepo[$rk] = $true }
        if ($nk -ne "") { $byName[$nk] = $true }
    }

    $recommendedForks = @{}
    foreach ($m in $list) {
        if ([bool](Get-CatalogProp $m "Recommended" $false) -and [string](Get-CatalogProp $m "ForkOf" "") -ne "") {
            $recommendedForks[([string]$m.ForkOf).ToLowerInvariant()] = $m
        }
    }
    foreach ($m in $list) {
        $rk = ([string]$m.Repo).ToLowerInvariant()
        if ($rk -eq "" -or -not $recommendedForks.ContainsKey($rk)) { continue }
        if ([bool](Get-CatalogProp $m "Recommended" $false)) { continue }
        $note = "A recommended fork is listed under Community."
        if ([string]$m.Summary -notlike "*$note*") {
            $m.Summary = (([string]$m.Summary).TrimEnd() + " " + $note).Trim()
        }
    }

    $sorted = @($list | Sort-Object -Property `
        @{ Expression = "Featured"; Descending = $true }, `
        @{ Expression = "Recommended"; Descending = $true }, `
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
        $forkOf = [string](Get-CatalogProp $m "ForkOf" "")
        $forkName = [string](Get-CatalogProp $m "ForkOfName" "")
        if ($q -ne "" -and ($m.Name -notlike "*$q*") -and ($m.Summary -notlike "*$q*") -and ($m.Category -notlike "*$q*") -and ($m.Repo -notlike "*$q*") -and ($forkOf -notlike "*$q*") -and ($forkName -notlike "*$q*")) { continue }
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
        # Assign first: wrapping the call in @() would nest the whole JSON array as a single element, hiding every release.
        $rels = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases?per_page=10" -Headers $headers -TimeoutSec 15 -ErrorAction Stop
        foreach ($cand in @($rels)) {
            if ([bool](Get-CatalogProp $cand "draft" $false)) { continue }
            if (-not $IncludePrerelease -and [bool](Get-CatalogProp $cand "prerelease" $false)) { continue }
            if (@(Get-CatalogProp $cand "assets" @()).Count -gt 0) { $rel = $cand; break }
        }
        if ($null -eq $rel -and @($rels).Count -gt 0) {
            # Fallback to newest non-draft prerelease with assets when repo only ships prereleases
            foreach ($cand in @($rels)) {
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
        $digest = [string](Get-CatalogProp $a "digest" "")
        $sha = if ($digest -match '(?i)^sha256:([0-9a-f]{64})$') { $Matches[1].ToLowerInvariant() } else { "" }
        $url = [string](Get-CatalogProp $a "browser_download_url" "")
        $size = [long](Get-CatalogProp $a "size" 0)
        if (-not (Test-ModAssetUsable $name $size $url)) { continue }
        $out.Add([pscustomobject]@{ Repo = $Repo; Tag = $tag; Name = $name; Size = $size; Sha256 = $sha; Url = $url })
    }
    $out.ToArray()
}

# One rule for every host: only Windows-usable mod packages, no tooling/source/other-platform builds, a sane size.
function Test-ModAssetUsable([string]$Name, [long]$Size, [string]$Url) {
    $ext = [IO.Path]::GetExtension($Name).ToLowerInvariant()
    if (@(".zip", ".dll", ".asi", ".luau", ".ini", ".cfg", ".toml") -notcontains $ext) { return $false }
    if ($Name -match '(?i)(?:^|[-_.])(sdk|linux|macos|android|ps5|arm64|win32|x86(?!_?64)|source|sources|src|symbols|debug|developer|build-assets)(?:[-_.]|$)') { return $false }
    if ($Url -eq "" -or $Size -le 0 -or $Size -gt 2147483648) { return $false }
    $true
}

# Gitea / Forgejo hosts (Codeberg, Codefloe): newest published release that carries a usable package.
function Get-GiteaReleaseAssets([string]$HostName, [string]$Repo) {
    if ($HostName -notmatch '^[a-zA-Z0-9][a-zA-Z0-9.-]*$') { throw "Invalid host '$HostName'." }
    if ($Repo -notmatch '^[a-zA-Z0-9][a-zA-Z0-9._-]*/[a-zA-Z0-9_][a-zA-Z0-9._-]*$') { throw "Invalid repository '$Repo'." }
    $headers = @{ "User-Agent" = (Get-RebarUpdateUserAgent) }
    $rels = Invoke-RestMethod -Uri "https://$HostName/api/v1/repos/$Repo/releases?limit=10" -Headers $headers -TimeoutSec 15 -ErrorAction Stop
    foreach ($rel in @($rels)) {
        if ([bool](Get-CatalogProp $rel "draft" $false)) { continue }
        $tag = [string](Get-CatalogProp $rel "tag_name" "")
        $out = New-Object System.Collections.Generic.List[object]
        foreach ($a in @(Get-CatalogProp $rel "assets" @())) {
            $name = [string](Get-CatalogProp $a "name" "")
            $url = [string](Get-CatalogProp $a "browser_download_url" "")
            $size = [long](Get-CatalogProp $a "size" 0)
            if (-not (Test-ModAssetUsable $name $size $url)) { continue }
            $out.Add([pscustomobject]@{ Repo = $Repo; Tag = $tag; Name = $name; Size = $size; Sha256 = ""; Url = $url })
        }
        if ($out.Count -gt 0) { return $out.ToArray() }
    }
    @()
}

# GitLab: a release lists its packages as asset links (the file name is in the link URL when the link has a title).
function Get-GitLabReleaseAssets([string]$HostName, [string]$Repo) {
    if ($HostName -notmatch '^[a-zA-Z0-9][a-zA-Z0-9.-]*$') { throw "Invalid host '$HostName'." }
    if ($Repo -notmatch '^[a-zA-Z0-9][a-zA-Z0-9._/-]*$') { throw "Invalid repository '$Repo'." }
    $headers = @{ "User-Agent" = (Get-RebarUpdateUserAgent) }
    $id = [Uri]::EscapeDataString($Repo)
    $rels = Invoke-RestMethod -Uri "https://$HostName/api/v4/projects/$id/releases?per_page=10" -Headers $headers -TimeoutSec 15 -ErrorAction Stop
    foreach ($rel in @($rels)) {
        $tag = [string](Get-CatalogProp $rel "tag_name" "")
        $assetsObj = Get-CatalogProp $rel "assets" $null
        $out = New-Object System.Collections.Generic.List[object]
        foreach ($l in @(Get-CatalogProp $assetsObj "links" @())) {
            if ($null -eq $l) { continue }
            $url = [string](Get-CatalogProp $l "direct_asset_url" "")
            if ($url -eq "") { $url = [string](Get-CatalogProp $l "url" "") }
            if ($url -notmatch '^https://') { continue }
            $name = [string](Get-CatalogProp $l "name" "")
            $leaf = [IO.Path]::GetFileName(([Uri]$url).AbsolutePath)
            if ([IO.Path]::GetExtension($name) -eq "" -or $name -match '\s') { $name = [Uri]::UnescapeDataString($leaf) }
            if (-not (Test-ModAssetUsable $name 1 $url)) { continue }
            # GitLab links carry no size; the download itself is size-checked by the installer.
            $out.Add([pscustomobject]@{ Repo = $Repo; Tag = $tag; Name = $name; Size = 1; Sha256 = ""; Url = $url })
        }
        if ($out.Count -gt 0) { return $out.ToArray() }
    }
    @()
}

function Get-ModReleaseAsset($Mod) {
    $apiType = [string](Get-CatalogProp $Mod "ApiType" "github")
    $pat = [string](Get-CatalogProp $Mod "AssetPattern" '(?i)\.(zip|dll|asi|luau)$')
    $assets = @()
    if ($apiType -eq "gitlab") {
        $assets = @(Get-GitLabReleaseAssets ([string]$Mod.Host) ([string]$Mod.Repo))
    } elseif ($apiType -eq "gitea") {
        $assets = @(Get-GiteaReleaseAssets ([string]$Mod.Host) ([string]$Mod.Repo))
    } elseif ($apiType -eq "kerosene") {
        try { $assets = @(Get-PortwatchGitHubAssets ([string]$Mod.Repo) $true) }
        catch { $assets = @(Get-GiteaReleaseAssets "git.kerosene.gg" "ACDevKit/Kerosene") }
    } elseif ($apiType -eq "github") {
        $assets = @(Get-PortwatchGitHubAssets ([string]$Mod.Repo) $false)
    }
    if ($assets.Count -eq 0) { return $null }
    # Config files that ship beside a bare .dll/.asi are companions, never the thing to install.
    $configExt = '(?i)\.(ini|cfg|toml)$'
    $main = @($assets | Where-Object { $_.Name -notmatch $configExt })
    $configs = @($assets | Where-Object { $_.Name -match $configExt })
    if ($main.Count -eq 0) { return $null }
    $pick = $null
    if ($pat -ne "") {
        $matched = @($main | Where-Object { $_.Name -match $pat })
        if ($matched.Count -gt 0) { $pick = $matched[0] }
    }
    if ($null -eq $pick) {
        # Prefer .zip, then .dll/.asi
        $zips = @($main | Where-Object { $_.Name -match '(?i)\.zip$' })
        $pick = if ($zips.Count -gt 0) { $zips[0] } else { $main[0] }
    }
    $companions = if ($pick.Name -match '(?i)\.zip$') { @() } else { @($configs | Where-Object { $_.Size -le 1048576 }) }
    Add-Member -InputObject $pick -NotePropertyName Companions -NotePropertyValue $companions -Force
    $pick
}

# Download the config files that ship beside a bare .dll/.asi and place them next to it.
# A file the user already has is kept (it may hold their settings); it still joins the mod's manifest.
function Install-ModCompanionFiles($Asset, [string]$TargetDir) {
    $done = New-Object System.Collections.Generic.List[string]
    $list = if ($null -ne $Asset -and $Asset.PSObject.Properties["Companions"]) { @($Asset.Companions) } else { @() }
    foreach ($c in $list) {
        if ($null -eq $c) { continue }   # a release with no config files carries an empty list, which reads back as one $null
        $leaf = [IO.Path]::GetFileName([string]$c.Name)
        if ($leaf -eq "" -or -not (Test-SafeZipEntryName $leaf $false)) { continue }
        $dest = [IO.Path]::Combine($TargetDir, $leaf)
        if ([IO.File]::Exists($dest)) { $done.Add($dest); continue }
        $tmp = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-moddl-" + [Guid]::NewGuid().ToString("N") + [IO.Path]::GetExtension($leaf))
        try {
            Invoke-WebRequest -Uri $c.Url -OutFile $tmp -Headers @{ "User-Agent" = (Get-RebarUpdateUserAgent) } -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop
            if (-not [string]::IsNullOrEmpty([string]$c.Sha256) -and -not (Get-RebarFileSha256 $tmp).Equals([string]$c.Sha256, [StringComparison]::OrdinalIgnoreCase)) { continue }
            [IO.File]::Copy($tmp, $dest, $false)
            $done.Add($dest)
        } catch { } finally {
            if ([IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } }
        }
    }
    $done.ToArray()
}

# ---------------------------------------------------------------- Unified Mod Archive / File Installer

function Get-RebarZipEntryNames($Zip) {
    $names = New-Object System.Collections.Generic.List[string]
    foreach ($entry in $Zip.Entries) {
        if ([string]::IsNullOrEmpty($entry.Name)) { continue }
        $names.Add($entry.FullName.Replace('\', '/').TrimStart('/'))
    }
    $names.ToArray()
}

function Get-RebarZipRootPrefix([string[]]$Names) {
    # A release zip often wraps everything in one folder. That folder is not part of the install.
    $files = @($Names | Where-Object { $_ -ne "" })
    if ($files.Count -eq 0) { return "" }
    $first = ($files[0] -split '/')[0]
    if ($first -eq "" -or $files[0].IndexOf('/') -lt 0) { return "" }
    $layout = @("plugins", "scripts", "profiles", "mods", "bin", "payload", "runtime", "tools", "source", "docs")
    if ($layout -contains $first.ToLowerInvariant()) { return "" }
    foreach ($name in $files) {
        if (-not $name.StartsWith($first + "/", [StringComparison]::OrdinalIgnoreCase)) { return "" }
    }
    $first
}

function Get-RebarModArchiveRelativePath([string]$EntryName, [string]$RootPrefix) {
    $rel = $EntryName.Replace('\', '/').TrimStart('/')
    if ($RootPrefix -ne "" -and $rel.StartsWith($RootPrefix + "/", [StringComparison]::OrdinalIgnoreCase)) {
        $rel = $rel.Substring($RootPrefix.Length + 1)
    }
    $rel
}

function Convert-RebarModArchivePath([string]$RelativePath) {
    # Authors wrap the real install in bin\ or payload\. Those wrappers are not part of the store.
    $rel = $RelativePath.Replace('\', '/').TrimStart('/')
    if ($rel -match '(?i)^bin/(plugins|scripts|profiles|mods)/') { $rel = $rel.Substring(4) }
    if ($rel -match '(?i)^payload/editor/(plugins/.+)$') { $rel = [string]$Matches[1] }
    elseif ($rel -match '(?i)^payload/(plugins|scripts|profiles|mods)/') { $rel = $rel.Substring(8) }
    $rel
}

function Test-RebarModArchiveLayout([string[]]$RelativePaths) {
    foreach ($rel in $RelativePaths) {
        $n = Convert-RebarModArchivePath $rel
        # A scripts folder counts only when it holds Luau. Menyoo ships installer scripts in scripts/.
        if ($n -match '(?i)^scripts/.+\.(luau|lua)$') { return $true }
        if ($n -match '(?i)^(plugins|profiles|mods)/') { return $true }
        if ($n -match '(?i)^runtime/') { return $true }
    }
    $false
}

function Test-RebarModArchiveSkip([string]$RelativePath) {
    $rel = $RelativePath.Replace('\', '/')
    $leaf = [IO.Path]::GetFileName($rel)
    $ext = [IO.Path]::GetExtension($leaf).ToLowerInvariant()
    if ($leaf -eq "" ) { return $true }
    if ($rel -match '(?i)^(source|docs|tools|optional|licenses|__macosx|vodka-bridge|crates)/') { return $true }
    if ($rel -match '(?i)^(payload/)?runtime/') { return $true }
    if ($ext -eq ".rs") { return $true }
    if ($leaf -match '(?i)^portwatch\.json$') { return $true }
    if ($ext -in @(".bat", ".cmd", ".sh", ".ps1", ".md") -and $rel.IndexOf('/') -lt 0) { return $true }
    # A root .exe is often the mod itself (TrueKeys). Drop only installer and preview programs.
    if ($ext -eq ".exe" -and $rel.IndexOf('/') -lt 0 -and $leaf -match '(?i)(setup|install|uninstall|preview|recover)') { return $true }
    if ($ext -in @(".bat", ".cmd", ".sh", ".ps1", ".pdb")) { return $true }
    if ($leaf -match '(?i)^(readme|license|licence|changelog|notice|install|uninstall|start here)') { return $true }
    $false
}

function Test-RebarUsesModLayout([string]$TargetModsDir) {
    # Catalog installs and the Mods page pass the shared store. A test or a game-folder install passes its own folder.
    if ([string]::IsNullOrWhiteSpace($TargetModsDir)) { return $true }
    try {
        $target = [IO.Path]::GetFullPath($TargetModsDir).TrimEnd('\')
        $roots = @(
            (Get-RebarModsRoot),
            (Get-RebarPluginsStoreDir),
            (Get-RebarScriptsStoreDir),
            (Get-RebarProfilesStoreDir)
        )
        foreach ($root in $roots) {
            if ([string]::Equals($target, ([IO.Path]::GetFullPath($root).TrimEnd('\')), [StringComparison]::OrdinalIgnoreCase)) { return $true }
        }
    } catch { }
    $false
}

function Get-RebarModArchivePlan([string[]]$RelativePaths) {
    # A script's asset folder belongs beside the script. A lib folder of modules belongs in scripts\lib.
    $stems = @{}
    $hasScript = $false
    $libModule = $false
    foreach ($raw in @($RelativePaths)) {
        $n = Convert-RebarModArchivePath $raw
        if ($n -eq "" -or (Test-RebarModArchiveSkip $raw)) { continue }
        $leaf = [IO.Path]::GetFileName($n)
        $ext = [IO.Path]::GetExtension($leaf).ToLowerInvariant()
        if ($ext -ne ".luau" -and $ext -ne ".lua") { continue }
        $underLib = ($n -match '(?i)(^|/)lib/[^/]+\.(luau|lua)$')
        if ($underLib) { $libModule = $true; continue }
        if ($n.IndexOf('/') -lt 0 -or $n -match '(?i)^scripts/[^/]+\.(luau|lua)$') {
            $hasScript = $true
            $stems[[IO.Path]::GetFileNameWithoutExtension($leaf).ToLowerInvariant()] = $true
        }
    }
    [pscustomobject]@{ ScriptStems = $stems; HasScript = $hasScript; LibModule = $libModule }
}

function Get-RebarModArchiveDest([string]$RelativePath, [bool]$HasLayout, [string[]]$ArchiveAsiStems, $Plan = $null) {
    # Place one package path on Rebar's store by following the folders the author shipped.
    # "" means the file is not part of the installed mod.
    $rel = $RelativePath.Replace('\', '/').TrimStart('/')
    if ($rel -eq "" -or (Test-RebarModArchiveSkip $rel)) { return "" }
    $rel = Convert-RebarModArchivePath $rel
    $leaf = [IO.Path]::GetFileName($rel)
    $ext = [IO.Path]::GetExtension($leaf).ToLowerInvariant()
    if ($rel -match '(?i)^plugins/(.+)$') {
        return [IO.Path]::Combine((Get-RebarPluginsStoreDir), ($Matches[1] -replace '/', '\'))
    }
    if ($rel -match '(?i)^scripts/(.+)$') {
        return [IO.Path]::Combine((Get-RebarScriptsStoreDir), ($Matches[1] -replace '/', '\'))
    }
    if ($rel -match '(?i)^profiles/(.+)$') {
        return [IO.Path]::Combine((Get-RebarProfilesStoreDir), ($Matches[1] -replace '/', '\'))
    }
    if ($rel -match '(?i)^mods/(.+)$') {
        return [IO.Path]::Combine((Get-RebarModsRoot), ($Matches[1] -replace '/', '\'))
    }
    if ($null -ne $Plan -and $rel.IndexOf('/') -ge 0) {
        $top = ($rel -split '/')[0]
        $rest = $rel.Substring($top.Length + 1)
        if ($Plan.ScriptStems.ContainsKey($top.ToLowerInvariant())) {
            return [IO.Path]::Combine((Get-RebarScriptsStoreDir), $top, ($rest -replace '/', '\'))
        }
        if ($Plan.HasScript -and $Plan.LibModule -and $top -ieq "lib") {
            return [IO.Path]::Combine((Get-RebarScriptsStoreDir), "lib", ($rest -replace '/', '\'))
        }
    }
    if ($HasLayout) {
        # A laid-out package can still drop a bare plugin or script beside those folders.
        if ($rel.IndexOf('/') -ge 0) { return "" }
    }
    $stem = [IO.Path]::GetFileNameWithoutExtension($leaf).ToLowerInvariant()
    if ($ext -eq ".asi") { return [IO.Path]::Combine((Get-RebarPluginsStoreDir), $leaf) }
    if ($ext -eq ".ini" -and ($ArchiveAsiStems -contains $stem)) { return [IO.Path]::Combine((Get-RebarPluginsStoreDir), $leaf) }
    if ($ext -eq ".luau" -or $ext -eq ".lua") { return [IO.Path]::Combine((Get-RebarScriptsStoreDir), $leaf) }
    if ($HasLayout -and $rel.IndexOf('/') -lt 0 -and $ext -in @(".dll", ".ini", ".json", ".toml", ".cfg")) {
        return [IO.Path]::Combine((Get-RebarModsRoot), $leaf)
    }
    if (-not $HasLayout) {
        # A .dll stays in the mods folder even when the same zip also has an .asi.
        if ($ext -eq ".dll") { return [IO.Path]::Combine((Get-RebarModsRoot), $leaf) }
        if ($ArchiveAsiStems.Count -gt 0 -and $rel.IndexOf('/') -lt 0) {
            return [IO.Path]::Combine((Get-RebarPluginsStoreDir), $leaf)
        }
        return [IO.Path]::Combine((Get-RebarModsRoot), ($rel -replace '/', '\'))
    }
    ""
}

function Test-RebarMenyooArchive([string[]]$RelativePaths) {
    $stuff = $false
    $dll = $false
    foreach ($rel in $RelativePaths) {
        $n = $rel.Replace('\', '/')
        if ($n -match '(?i)^menyooStuff/') { $stuff = $true }
        if ($n -match '(?i)(^|/)MenyooDX12\.dll$') { $dll = $true }
    }
    $stuff -and $dll
}

function Get-RebarMenyooArchiveDest([string]$RelativePath) {
    # Menyoo's zip is a kit. The mods-folder install is MenyooDX12.dll plus menyooStuff.
    $rel = $RelativePath.Replace('\', '/').TrimStart('/')
    if ($rel -match '(?i)^menyooStuff/(.+)$') {
        return [IO.Path]::Combine((Get-RebarModsRoot), "menyooStuff", ($Matches[1] -replace '/', '\'))
    }
    if ($rel -match '(?i)^(bins/both/)?MenyooDX12\.dll$') {
        return [IO.Path]::Combine((Get-RebarModsRoot), "MenyooDX12.dll")
    }
    ""
}

function Update-RebarViseScriptLimits {
    # VISE loads a limited number of scripts. A mod that adds scripts raises a limit that is too low.
    $dir = Get-RebarScriptsStoreDir
    if (-not [IO.Directory]::Exists($dir)) { return }
    $scripts = @([IO.Directory]::GetFiles($dir, "*.luau"))
    if ($scripts.Count -eq 0) { return }
    $biggest = 0
    foreach ($file in $scripts) {
        $len = ([IO.FileInfo]$file).Length
        if ($len -gt $biggest) { $biggest = $len }
    }
    $ini = [IO.Path]::Combine((Get-RebarViseStoreDir), "vise.ini")
    if (-not [IO.File]::Exists($ini)) { return }
    $text = [IO.File]::ReadAllText($ini)
    $updated = $text
    $countMatch = [regex]::Match($updated, '(?im)^[ \t]*max_scripts[ \t]*=[ \t]*(\d+)')
    $need = [Math]::Min(64, [Math]::Max(32, $scripts.Count))
    if ($scripts.Count -gt 32) {
        if ($countMatch.Success) {
            if ([int]$countMatch.Groups[1].Value -lt $need) {
                $updated = [regex]::Replace($updated, '(?im)^([ \t]*max_scripts[ \t]*=[ \t]*)\d+', ('${1}' + $need), 1)
            }
        } else {
            $nl = if ($updated.Contains("`r`n")) { "`r`n" } else { "`n" }
            if ($updated -notmatch '(?im)^[ \t]*\[vise\][ \t]*\r?$') { $updated = "[vise]" + $nl + $updated }
            $updated = [regex]::Replace($updated, '(?im)^([ \t]*\[vise\][ \t]*)(\r?\n|$)', ('$1' + $nl + "max_scripts = $need" + $nl), 1)
        }
    }
    $byteMatch = [regex]::Match($updated, '(?im)^[ \t]*max_source_bytes[ \t]*=[ \t]*(\d+)')
    if ($biggest -gt 65536) {
        if ($byteMatch.Success -and [int]$byteMatch.Groups[1].Value -lt $biggest) {
            $updated = [regex]::Replace($updated, '(?im)^([ \t]*max_source_bytes[ \t]*=[ \t]*)\d+', '${1}262144', 1)
        } elseif (-not $byteMatch.Success -and $biggest -gt 262144) {
            $nl = if ($updated.Contains("`r`n")) { "`r`n" } else { "`n" }
            $updated = $updated.TrimEnd() + $nl + "max_source_bytes = 262144" + $nl
        }
    }
    if ($updated -ne $text) {
        [IO.File]::WriteAllText($ini, $updated)
    }
}

function Remove-RebarReplacedModFiles([string]$ModId, [string[]]$Keep) {
    $prev = Get-InstalledModManifest $ModId
    if ($null -eq $prev) { return }
    $keepSet = @{}
    foreach ($path in @($Keep)) {
        if ([string]$path -ne "") { $keepSet[$path.ToLowerInvariant()] = $true }
    }
    foreach ($fp in @($prev.Files)) {
        $p = [string]$fp
        if ($p -eq "" -or $keepSet.ContainsKey($p.ToLowerInvariant())) { continue }
        foreach ($cand in @($p, "$p.off")) {
            if ([IO.File]::Exists($cand)) { try { [IO.File]::Delete($cand) } catch { } }
        }
    }
}

function Test-RebarCarLogosArchive([string[]]$RelativePaths) {
    # Real Car Logos ships a loader and a logo pack. The patches it reads are built from the game by logos-installeur.exe.
    $have = @{}
    foreach ($rel in @($RelativePaths)) {
        $leaf = [IO.Path]::GetFileName(([string]$rel).Replace('\', '/')).ToLowerInvariant()
        if ($leaf -ne "") { $have[$leaf] = $true }
    }
    $have.ContainsKey("logos-installeur.exe") -and $have.ContainsKey("logos.pak") -and $have.ContainsKey("carswap.dll")
}

function Get-RebarModInstallGameDir {
    # The game folder the package installer reads. A test store can point REBAR_GAME_DIR at its own folder.
    $cands = New-Object System.Collections.Generic.List[string]
    if ([string]$env:REBAR_MODS_ROOT -ne "" -and [string]$env:REBAR_GAME_DIR -ne "") { $cands.Add([string]$env:REBAR_GAME_DIR) }
    try {
        if (Get-Command -Name Get-RebarApp -CommandType Function -ErrorAction SilentlyContinue) {
            $app = Get-RebarApp
            if ($null -ne $app -and $null -ne $app.Folders -and [string]$app.Folders.GameDir -ne "") { $cands.Add([string]$app.Folders.GameDir) }
        }
    } catch { }
    $roots = New-Object System.Collections.Generic.List[string]
    $roots.Add("C:\Rebar")
    try { $roots.Add((Get-RebarHomeDir)) } catch { }
    foreach ($root in $roots) {
        $file = [IO.Path]::Combine($root, "game-dir.txt")
        if (-not [IO.File]::Exists($file)) { continue }
        try {
            $line = ([IO.File]::ReadAllLines($file) | Select-Object -First 1)
            if ([string]$line -ne "") { $cands.Add($line.Trim().Trim('"')) }
        } catch { }
    }
    if ([string]$env:REBAR_GAME_DIR -ne "") { $cands.Add([string]$env:REBAR_GAME_DIR) }
    foreach ($dir in $cands) {
        if ([string]::IsNullOrWhiteSpace($dir)) { continue }
        try {
            $full = [IO.Path]::GetFullPath($dir).TrimEnd('\')
            if ([IO.File]::Exists([IO.Path]::Combine($full, "game_scarlett_master.exe"))) { return $full }
        } catch { }
    }
    ""
}

function Install-RebarCarLogosPackage([string]$ZipPath, [string]$ModsDir) {
    # Unpack the release and run its installer. Copying carswap.dll alone loads the mod and changes nothing:
    # the loader reads mods\carswap\*.carpatch, which the installer builds from the player's game.
    if (-not (Update-RebarStagingLayout)) { throw "Close the game before installing mods." }
    $game = Get-RebarModInstallGameDir
    if ($game -eq "") { throw "Set the Game folder before installing Real Car Logos. The installer builds the patches from that copy of the game." }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $stage = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-carlogos-" + [Guid]::NewGuid().ToString("N"))
    [void][IO.Directory]::CreateDirectory($stage)
    try {
        $zip = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
        try {
            $names = @(Get-RebarZipEntryNames $zip)
            $prefix = Get-RebarZipRootPrefix $names
            foreach ($entry in $zip.Entries) {
                if ([string]::IsNullOrEmpty($entry.Name)) { continue }
                if (-not (Test-SafeZipEntryName $entry.FullName $false)) { throw "Blocked unsafe or system-proxy archive entry: $($entry.FullName)" }
                $rel = Get-RebarModArchiveRelativePath $entry.FullName $prefix
                if ($rel -eq "" -or $rel.Contains("..")) { continue }
                $dest = [IO.Path]::Combine($stage, ($rel -replace '/', '\'))
                $parent = [IO.Path]::GetDirectoryName($dest)
                if ($parent -and -not [IO.Directory]::Exists($parent)) { [void][IO.Directory]::CreateDirectory($parent) }
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $dest, $true)
            }
        } finally { $zip.Dispose() }
        $installer = [IO.Path]::Combine($stage, "logos-installeur.exe")
        $pak = [IO.Path]::Combine($stage, "logos.pak")
        $dll = [IO.Path]::Combine($stage, "carswap.dll")
        if (-not [IO.File]::Exists($installer) -or -not (Test-Pe64Binary $installer)) { throw "The Real Car Logos package is missing logos-installeur.exe." }
        if (-not [IO.File]::Exists($pak)) { throw "The Real Car Logos package is missing logos.pak." }
        if (-not [IO.File]::Exists($dll) -or -not (Test-Pe64Binary $dll)) { throw "The Real Car Logos package is missing carswap.dll." }
        [void][IO.Directory]::CreateDirectory($ModsDir)
        $output = & $installer --jeu $game --mods $ModsDir --oui 2>&1 | Out-String
        if ($LASTEXITCODE -ne 0) {
            $detail = ([string]$output).Trim()
            if ($detail -eq "") { $detail = "logos-installeur.exe exited with code $LASTEXITCODE." }
            throw "Real Car Logos could not build its patches. $detail"
        }
        $installed = New-Object System.Collections.Generic.List[string]
        $liveDll = [IO.Path]::Combine($ModsDir, "carswap.dll")
        if (-not [IO.File]::Exists($liveDll)) { throw "Real Car Logos did not place carswap.dll in the mods folder." }
        $installed.Add($liveDll)
        $livePak = [IO.Path]::Combine($ModsDir, "logos.pak")
        if (-not [IO.File]::Exists($livePak)) {
            if (-not (Copy-RebarModFile $pak $livePak)) { throw "Could not write logos.pak." }
        }
        $installed.Add($livePak)
        $car = [IO.Path]::Combine($ModsDir, "carswap")
        $patches = @()
        if ([IO.Directory]::Exists($car)) { $patches = @([IO.Directory]::GetFiles($car, "*.carpatch")) }
        if ($patches.Count -eq 0) { throw "Real Car Logos built no car patches. The mod would load and change nothing." }
        foreach ($file in @([IO.Directory]::GetFiles($car, "*", [IO.SearchOption]::AllDirectories))) { $installed.Add($file) }
        foreach ($doc in @("CREDITS.txt", "LISEZMOI.txt")) {
            $src = [IO.Path]::Combine($stage, $doc)
            $dest = [IO.Path]::Combine($ModsDir, $doc)
            if ([IO.File]::Exists($src) -and (Copy-RebarModFile $src $dest)) { $installed.Add($dest) }
        }
        $installed.ToArray()
    } finally {
        try { [IO.Directory]::Delete($stage, $true) } catch { }
    }
}

function Install-ModArchiveOrFile([string]$SourcePath, [string]$TargetModsDir, [string]$ModId, [string]$ModName, [string]$Version = "", [string]$SourceLabel = "local", [bool]$AllowViseXinput = $false, [string]$ExpectedSha256 = "", [bool]$PreserveSubdirs = $false, [string]$FileName = "", [bool]$PreserveExistingConfig = $false, [bool]$SkipLayoutRepair = $false) {
    if (-not [IO.File]::Exists($SourcePath)) { throw "Mod package not found: $SourcePath" }
    if ($ExpectedSha256 -ne "") {
        $actual = Get-RebarFileSha256 $SourcePath
        if (-not $actual.Equals($ExpectedSha256, [StringComparison]::OrdinalIgnoreCase)) {
            throw "File verification failed for $ModName. Nothing was installed."
        }
    }
    $installed = New-Object System.Collections.Generic.List[string]
    # A download is saved under a temporary name; a loose file must land under the name the author gave it.
    $realName = if ($FileName -ne "") { [IO.Path]::GetFileName($FileName) } else { [IO.Path]::GetFileName($SourcePath) }
    $ext = [IO.Path]::GetExtension($realName).ToLowerInvariant()
    $layoutInstall = Test-RebarUsesModLayout $TargetModsDir
    if ($layoutInstall) {
        if (-not (Update-RebarStagingLayout)) { throw "Close the game before installing mods." }
        $TargetModsDir = Get-RebarModsRoot
    }

    if ($ext -eq ".zip") {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [System.IO.Compression.ZipFile]::OpenRead($SourcePath)
        $stage = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-modstage-" + [Guid]::NewGuid().ToString("N"))
        [void][IO.Directory]::CreateDirectory($stage)
        try {
            $entryNames = @(Get-RebarZipEntryNames $zip)
            $bundle = @($entryNames | Where-Object { $_ -match '(?i)(^|/)runtime/plugins/LeonidaExchange\.asi$' }).Count -gt 0
            $rootPrefix = Get-RebarZipRootPrefix $entryNames
            $relative = @($entryNames | ForEach-Object { Get-RebarModArchiveRelativePath $_ $rootPrefix })
            $hasLayout = Test-RebarModArchiveLayout $relative
            $plan = Get-RebarModArchivePlan $relative
            $carLogos = Test-RebarCarLogosArchive $relative
            $menyoo = Test-RebarMenyooArchive $relative
            $asiStems = @($relative | Where-Object { $_ -match '(?i)\.asi$' } | ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_).ToLowerInvariant() })
            $dllStems = @($relative | Where-Object { $_ -match '(?i)\.dll$' } | ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_).ToLowerInvariant() })
            $viseStarts = $false
            if (Get-Command -Name Test-RebarViseStore -CommandType Function -ErrorAction SilentlyContinue) { $viseStarts = [bool](Test-RebarViseStore) }
            foreach ($entry in $zip.Entries) {
                if ([string]::IsNullOrEmpty($entry.Name)) { continue }
                if (-not (Test-SafeZipEntryName $entry.FullName $AllowViseXinput)) {
                    $leafName = [IO.Path]::GetFileName($entry.FullName).ToLowerInvariant()
                    $proxy = ((Get-BlockedSystemProxyDlls) -contains $leafName) -or ($leafName -eq "xinput1_4.dll")
                    if ($proxy) { continue }
                    throw "Blocked unsafe or system-proxy archive entry: $($entry.FullName)"
                }
                $rel = Get-RebarModArchiveRelativePath $entry.FullName $rootPrefix
                $dest = ""
                if ($carLogos) {
                    # The package installer writes the loader, the pack, and the patches. A plain copy is not an install.
                    continue
                } elseif ($bundle) {
                    $dest = Get-LeonidaExchangeBundleDest $entry.FullName
                } elseif ($layoutInstall) {
                    $leafName = [IO.Path]::GetFileName($rel)
                    $stemName = [IO.Path]::GetFileNameWithoutExtension($leafName).ToLowerInvariant()
                    $sameStemDll = ($leafName -match '(?i)\.dll$') -and ($asiStems -contains $stemName) -and ($dllStems -contains $stemName)
                    if ($sameStemDll) {
                        # worldsmith.asi and worldsmith.dll are the same trainer. One copy is enough.
                        $dest = ""
                    } elseif ($viseStarts -and (Get-RebarViseRuntimeNames) -contains $leafName) {
                        # A package never replaces VISE's own files, ViceHook.dll included.
                        $dest = ""
                    } elseif ($rel -match '(?i)^tools/ViseLoader\.dll$') {
                        # The drug mod's own installer copies this into the mods folder only when VISE is not already started.
                        if (-not $viseStarts) { $dest = [IO.Path]::Combine((Get-RebarModsRoot), "ViseLoader.dll") }
                    } elseif ($menyoo) {
                        $dest = Get-RebarMenyooArchiveDest $rel
                    } else {
                        $dest = Get-RebarModArchiveDest $rel $hasLayout $asiStems $plan
                    }
                } else {
                    if (Test-RebarModArchiveSkip $rel) { continue }
                    $dest = [IO.Path]::Combine($TargetModsDir, ($rel -replace '/', '\'))
                }
                if ($dest -eq "") { continue }
                $eExt = [IO.Path]::GetExtension($entry.Name).ToLowerInvariant()
                $tmpOut = [IO.Path]::Combine($stage, ([Guid]::NewGuid().ToString("N") + "-" + $entry.Name))
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $tmpOut, $true)
                if (($eExt -eq ".dll" -or $eExt -eq ".asi" -or $eExt -eq ".exe") -and -not (Test-Pe64Binary $tmpOut)) {
                    throw "Refused invalid binary inside archive: $($entry.Name)"
                }
                $dp = [IO.Path]::GetDirectoryName($dest)
                if ($dp -and -not [IO.Directory]::Exists($dp)) { [void][IO.Directory]::CreateDirectory($dp) }
                $keepCfg = $PreserveExistingConfig -and ($eExt -in @(".ini", ".cfg", ".toml")) -and [IO.File]::Exists($dest)
                if (-not $keepCfg) { [IO.File]::Copy($tmpOut, $dest, $true) }
                $installed.Add($dest)
            }
        } finally {
            $zip.Dispose()
            try { [IO.Directory]::Delete($stage, $true) } catch { }
        }
        if ($carLogos) {
            $modsForLogos = if ($layoutInstall) { Get-RebarModsRoot } else { $TargetModsDir }
            foreach ($path in @(Install-RebarCarLogosPackage $SourcePath $modsForLogos)) { $installed.Add($path) }
        }
    } elseif (@(".dll", ".asi", ".luau", ".ini") -contains $ext) {
        $leaf = $realName
        if (-not (Test-SafeZipEntryName $leaf $AllowViseXinput)) {
            throw "Blocked unsafe or system-proxy filename: $leaf"
        }
        if (($ext -eq ".dll" -or $ext -eq ".asi") -and -not (Test-Pe64Binary $SourcePath)) {
            throw "Refused invalid binary: $leaf"
        }
        if ($layoutInstall) {
            $asiStems = @()
            if ($ext -eq ".asi") { $asiStems = @([IO.Path]::GetFileNameWithoutExtension($leaf).ToLowerInvariant()) }
            $dest = Get-RebarModArchiveDest $leaf $false $asiStems
            if ($dest -eq "") { $dest = [IO.Path]::Combine((Get-RebarModsRoot), $leaf) }
            $TargetModsDir = [IO.Path]::GetDirectoryName($dest)
        } else {
            $dest = [IO.Path]::Combine($TargetModsDir, $leaf)
        }
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest))
        $keepCfg = $PreserveExistingConfig -and ($ext -eq ".ini") -and [IO.File]::Exists($dest)
        if (-not $keepCfg) { [IO.File]::Copy($SourcePath, $dest, $true) }
        $installed.Add($dest)
    } else {
        throw "Unsupported mod package type '$ext'. Use .zip, .dll, .asi, .luau, or .ini."
    }

    if ($installed.Count -eq 0) { throw "No installable mod files were found in the package." }
    if ($layoutInstall) {
        [void](Move-RebarLooseAsiToPlugins)
        # A catalog install saves the manifest as soon as the files land. The sync that
        # follows repairs the store.
        if (-not $SkipLayoutRepair) { [void](Repair-RebarInstalledModLayout) }
        $rewritten = New-Object System.Collections.Generic.List[string]
        foreach ($path in @($installed)) {
            $live = Resolve-RebarInstalledModPath ([string]$path)
            if ($live -eq "") { continue }
            if (-not [IO.File]::Exists($live)) {
                $leaf = [IO.Path]::GetFileName($live)
                $plug = [IO.Path]::Combine((Get-RebarPluginsStoreDir), $leaf)
                if ([IO.File]::Exists($plug)) { $live = $plug }
                else {
                    $parent = [IO.Path]::GetFileName([IO.Path]::GetDirectoryName($live))
                    $nested = [IO.Path]::Combine((Get-RebarPluginsStoreDir), $parent, $leaf)
                    if ($parent -ne "" -and [IO.File]::Exists($nested)) { $live = $nested }
                    else {
                        $modsRootNow = Get-RebarModsRoot
                        if ($live.StartsWith($modsRootNow, [StringComparison]::OrdinalIgnoreCase)) {
                            $tail = $live.Substring($modsRootNow.Length).TrimStart('\')
                            $moved = [IO.Path]::Combine((Get-RebarPluginsStoreDir), $tail)
                            if ([IO.File]::Exists($moved)) { $live = $moved }
                        }
                    }
                }
            }
            $rewritten.Add($live)
        }
        $installed = $rewritten
        Update-RebarViseScriptLimits
    }
    Remove-RebarReplacedModFiles $ModId $installed.ToArray()
    $landed = $TargetModsDir
    if ($layoutInstall) {
        $parents = @($installed | ForEach-Object { [IO.Path]::GetDirectoryName($_) } | Sort-Object -Unique)
        if ($parents.Count -eq 1) { $landed = [string]$parents[0] }
    }
    $manifest = Save-ModManifest $ModId $ModName $Version $SourceLabel $installed.ToArray() $landed $false
    [pscustomobject]@{ Id = $ModId; Name = $ModName; Files = $installed.ToArray(); Manifest = $manifest; TargetDir = $landed }
}

function Get-LeonidaExchangeBundleDest([string]$FullName) {
    # The release zip already uses the VISE layout. The script and its modules go in scripts, the icon beside them,
    # the plugin in plugins, and the Vodka adapter in the mods root. The bundled VISE runtime and the recovery tool stay out.
    $n = $FullName.Replace('\', '/').TrimStart('/')
    $n = [regex]::Replace($n, '^[^/]+/(?=(runtime|scripts|tools)/)', '')
    if ($n -match '(?i)^runtime/plugins/([^/]+\.asi)$') {
        $asi = [string]$Matches[1]
        if ($asi -match '(?i)^vise-') { return "" }
        return [IO.Path]::Combine((Get-RebarPluginsStoreDir), $asi)
    }
    if ($n -ieq "runtime/mods/LeonidaViseVodka.dll") { return [IO.Path]::Combine((Get-RebarModsRoot), "LeonidaViseVodka.dll") }
    if ($n -ieq "scripts/leonida_exchange.luau") { return [IO.Path]::Combine((Get-RebarScriptsStoreDir), "leonida_exchange.luau") }
    if ($n -match '(?i)^scripts/lib/(lx_[^/]+\.(luau|wav))$') { return [IO.Path]::Combine((Get-RebarScriptsStoreDir), "lib", $Matches[1]) }
    if ($n -ieq "scripts/leonida_exchange/icon.png") { return [IO.Path]::Combine((Get-RebarScriptsStoreDir), "leonida_exchange", "icon.png") }
    ""
}

function Get-RebarModInstallDir([string]$Dir, [bool]$HasAsi) {
    # An .asi mod, with its .ini, belongs in VISE's plugins folder; a plain .dll mod stays in Rebar\mods.
    if (-not $HasAsi) { return $Dir }
    try {
        $a = [IO.Path]::GetFullPath($Dir).TrimEnd('\')
        $b = [IO.Path]::GetFullPath((Get-RebarModsRoot)).TrimEnd('\')
        if ([string]::Equals($a, $b, [StringComparison]::OrdinalIgnoreCase)) { return (Get-RebarPluginsStoreDir) }
    } catch { }
    $Dir
}

# ---------------------------------------------------------------- Structured Visual + Raw INI Editor

function Get-ModIniFiles([string]$Exe, [string]$ExtraModsDir = "") {
    $dirs = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    $addDir = {
        param([string]$DirPath, [string]$ShortLabel, [bool]$Recurse)
        if ([string]::IsNullOrWhiteSpace($DirPath) -or -not [IO.Directory]::Exists($DirPath)) { return }
        $norm = [IO.Path]::GetFullPath($DirPath).TrimEnd('\').ToLowerInvariant()
        if ($seen.ContainsKey($norm)) { return }
        $seen[$norm] = $true
        $dirs.Add([pscustomobject]@{ Path = $DirPath; Label = $ShortLabel; Recurse = $Recurse })
    }
    $exeDirForIni = ""
    if ($Exe -ne "" -and [IO.File]::Exists($Exe)) { $exeDirForIni = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Exe)) }
    foreach ($f in @(Get-ModFolders $Exe "" $ExtraModsDir)) {
        if (-not $f.Exists) { continue }
        # The build folder itself lists only its own loose .ini files. Its plugins, scripts and mod folders are added below.
        $recurse = $true
        if ($exeDirForIni -ne "") {
            try {
                if ([string]::Equals([IO.Path]::GetFullPath([string]$f.Path).TrimEnd('\'), [IO.Path]::GetFullPath($exeDirForIni).TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)) { $recurse = $false }
            } catch { }
        }
        & $addDir $f.Path "mods" $recurse
    }
    & $addDir (Get-RebarPluginsStoreDir) "plugins" $true
    & $addDir (Get-RebarScriptsStoreDir) "scripts" $true
    & $addDir (Get-RebarProfilesStoreDir) "profiles" $true
    & $addDir (Get-RebarViseStoreDir) "vise" $false
    if ($Exe -ne "" -and [IO.File]::Exists($Exe)) {
        $exeDir = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Exe))
        & $addDir ([IO.Path]::Combine($exeDir, "plugins")) "plugins" $true
        & $addDir ([IO.Path]::Combine($exeDir, "scripts")) "scripts" $true
        & $addDir ([IO.Path]::Combine($exeDir, "profiles")) "profiles" $true
        & $addDir $exeDir "build" $false
        $modsRoot = Get-RebarModsRoot
        if ([IO.Directory]::Exists($modsRoot)) {
            foreach ($sub in @([IO.Directory]::GetDirectories($modsRoot))) {
                $leaf = [IO.Path]::GetFileName($sub).ToLowerInvariant()
                if (@("vise", "plugins", "profiles", "scripts", "mods") -contains $leaf) { continue }
                if ((Get-Command -Name Test-IsLinkedPath -CommandType Function -ErrorAction SilentlyContinue) -and (Test-IsLinkedPath $sub)) { continue }
                & $addDir $sub $leaf $true
                & $addDir ([IO.Path]::Combine($exeDir, [IO.Path]::GetFileName($sub))) $leaf $true
            }
        }
    }
    $found = New-Object System.Collections.Generic.List[object]
    $seenFile = @{}
    foreach ($d in $dirs) {
        $stack = New-Object System.Collections.Generic.Stack[string]
        $stack.Push([string]$d.Path)
        while ($stack.Count -gt 0) {
            $dir = $stack.Pop()
            foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter "*.ini" -File -ErrorAction SilentlyContinue | Sort-Object Name)) {
                $fk = $f.FullName.ToLowerInvariant()
                if ($seenFile.ContainsKey($fk)) { continue }
                $seenFile[$fk] = $true
                $found.Add([pscustomobject]@{
                    Name    = $f.Name
                    Path    = $f.FullName
                    Folder  = $f.DirectoryName
                    Display = "$(Get-RebarFriendlyName $f.Name)  ($($d.Label))"
                })
            }
            if (-not [bool]$d.Recurse) { continue }
            foreach ($sub in @(Get-ChildItem -LiteralPath $dir -Directory -ErrorAction SilentlyContinue)) {
                if ((Get-Command -Name Test-IsLinkedPath -CommandType Function -ErrorAction SilentlyContinue) -and (Test-IsLinkedPath $sub.FullName)) { continue }
                $stack.Push($sub.FullName)
            }
        }
    }
    $found.ToArray()
}

function Copy-ModIniToBuild([string]$Path, [string]$Exe) {
    # The build folder keeps its own copy of Rebar\mods (see Sync-RebarModClone). An .ini saved in Rebar\mods
    # is written to the same place in that copy at once, so the build does not wait for the next sync. That is
    # plugins, profiles and scripts: where an .asi mod's .ini lives.
    # Returns the copy's path, or "" when there is none to update.
    if ([string]::IsNullOrWhiteSpace($Path) -or [string]::IsNullOrWhiteSpace($Exe) -or -not [IO.File]::Exists($Exe)) { return "" }
    try {
        $exeDir = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Exe)).TrimEnd('\')
        $full = [IO.Path]::GetFullPath($Path)
        if ($full.StartsWith($exeDir + "\", [StringComparison]::OrdinalIgnoreCase)) { return "" }
        $pairs = @(
            @{ Store = (Get-RebarPluginsStoreDir); Dest = "plugins" }
            @{ Store = (Get-RebarProfilesStoreDir); Dest = "profiles" }
            @{ Store = (Get-RebarScriptsStoreDir); Dest = "scripts" }
        )
        $rel = ""; $destDir = ""
        foreach ($p in $pairs) {
            $root = [IO.Path]::GetFullPath([string]$p.Store).TrimEnd('\')
            if ($full.StartsWith($root + "\", [StringComparison]::OrdinalIgnoreCase)) {
                $rel = $full.Substring($root.Length + 1); $destDir = [string]$p.Dest; break
            }
        }
        if ($destDir -eq "") {
            $modsRoot = [IO.Path]::GetFullPath((Get-RebarModsRoot)).TrimEnd('\')
            if ($full.StartsWith($modsRoot + "\", [StringComparison]::OrdinalIgnoreCase)) {
                $rel = $full.Substring($modsRoot.Length + 1)
                $destDir = "."
            }
        }
        if ($destDir -eq "") { return "" }
        $folder = if ($destDir -eq ".") { $exeDir } else { [IO.Path]::Combine($exeDir, $destDir) }
        if (Test-IsLinkedPath $folder) { return "" }   # an older link: it already is the same file
        $dest = [IO.Path]::Combine($folder, $rel)
        if (Copy-RebarModFile $full $dest) { return $dest }
    } catch { }
    ""
}

function Save-ModIniFile([string]$Path, [string]$Contents, [string]$Exe = "") {
    if ([string]::IsNullOrWhiteSpace($Path)) { throw "No config file selected." }
    if ([IO.Path]::GetExtension($Path).ToLowerInvariant() -ne ".ini") { throw "Only .ini files can be saved in the config editor." }
    $tmp = "$Path.tmp-$PID"
    [IO.File]::WriteAllText($tmp, $Contents, (New-Object System.Text.UTF8Encoding $false))
    if ([IO.File]::Exists($Path)) { [IO.File]::Replace($tmp, $Path, [NullString]::Value) } else { [IO.File]::Move($tmp, $Path) }
    [void](Copy-ModIniToBuild $Path $Exe)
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

function Test-IniBooleanSetting([string]$Key, [string]$Value, [string]$Comment = "") {
    # A setting whose note offers "off" as one answer among others (a button name, a key: key_clutch, hands_off ...)
    # only reads off right now. It stays a text box so any of those can be typed back in.
    if (([string]$Value).Trim() -ieq "off" -and $Comment -match '(?i)(\bor\s+"off"|"off"\s*\.|\bcan be\s+"off")') {
        return [pscustomobject]@{ IsBool = $false; Style = "text"; Checked = $false }
    }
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
            $bInfo = Test-IniBooleanSetting $k $v $hint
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
        $target = Get-RebarModsRoot
        $res = Install-ModArchiveOrFile $candidate.FullName $target $mod.Id $mod.Name "community" "community" $false "" $false
        Request-UiModsSync $App
        Update-ModsView $App -SkipSync -Force
        Update-ModsIniPicker $App -Force
        Update-ModsCatalogList $App
        Set-Status $App "Installed $($mod.Name)." "ok"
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

function Show-ModsSubTab($App, [string]$TabName, [switch]$SkipSync, [ValidateSet("All", "Banner", "View", "Ini")][string]$Part = "All") {
    # -Part lets the page loader run the tab in pieces (banner, rows, config picker), one per turn.
    if ($TabName -ne "Installed" -and $TabName -ne "Catalog") { $TabName = "Installed" }
    if ($Part -eq "View") { Update-ModsView $App -SkipSync:$SkipSync; return }
    if ($Part -eq "Ini") { Update-ModsIniPicker $App; return }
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
    if ($Part -eq "Banner" -and $TabName -eq "Installed") { return }
    if ($TabName -eq "Installed") {
        Update-ModsView $App -SkipSync:$SkipSync
        Update-ModsIniPicker $App
        if (Get-Command -Name Start-UiModsUpdateCheck -CommandType Function -ErrorAction SilentlyContinue) {
            Start-UiModsUpdateCheck $App
        }
    } elseif ($TabName -eq "Catalog") {
        # A prefetched catalog is already built; only draw it when something changed since.
        if (-not [bool]$App.ModsCatalogFresh) { Update-ModsCatalogList $App }
        if (-not [bool]$App.ModsCatalogLoaded -and -not [bool]$App.ModsCatalogLoading -and -not [bool]$App.Headless) {
            Start-UiModsCatalogLoad $App
        }
    }
}

function Invoke-UiModsSubTab($App, $Control, $Info) {
    $tab = if ($null -ne $Control -and [string]$Control.Tag -ne "") { [string]$Control.Tag } else { "Installed" }
    # Opening the page already started the background file sync; the tab switch only redraws.
    Show-ModsSubTab $App $tab -SkipSync:(-not ([bool]$App.Headless -or $null -eq $App.Root))
}

function Get-ModsPageSnapshot([string]$Exe, [string]$ExtraModsDir = "") {
    # Disk scan for the Mods page. The live window runs this in a background job.
    $app = @{ Settings = @{ Exe = $Exe; ModsDir = $ExtraModsDir }; UnifiedModsCatalog = $null }
    $folders = @(Get-ModFolders $Exe "" $ExtraModsDir)
    if ($Exe -ne "") {
        $exeDir = [IO.Path]::GetDirectoryName($Exe)
        if ($exeDir) {
            $plug = [IO.Path]::Combine($exeDir, "plugins")
            if ([IO.Directory]::Exists($plug)) {
                $hasPlug = @($folders | Where-Object { [string]::Equals([string]$_.Path, $plug, [StringComparison]::OrdinalIgnoreCase) }).Count -gt 0
                if (-not $hasPlug) { $folders += [pscustomobject]@{ Path = $plug; Label = "VISE plugins"; Exists = $true } }
            }
        }
    }
    [pscustomobject]@{
        Exe = $Exe
        ModsDir = $ExtraModsDir
        Entries = @(Get-InstalledModsPageEntries $app)
        Inis = @(Get-ModIniFiles $Exe $ExtraModsDir)
        Prereq = Get-ModPrerequisitesStatus $Exe
        Folders = @($folders)
    }
}

function Test-UiModsLive($App) {
    -not ([bool]$App.Headless -or $null -eq $App.Root)
}

function Test-ModsPageSnapshotReady($App) {
    if (-not $App.ContainsKey("ModsPageSnapshot") -or $null -eq $App.ModsPageSnapshot) { return $false }
    if ($App.ContainsKey("ModsPageSnapshotStale") -and [bool]$App.ModsPageSnapshotStale) { return $false }
    $exe = [string]$App.Settings.Exe
    $extra = if ($null -ne $App.Settings -and $App.Settings.Contains("ModsDir")) { [string]$App.Settings.ModsDir } else { "" }
    ([string]$App.ModsPageSnapshot.Exe -eq $exe) -and ([string]$App.ModsPageSnapshot.ModsDir -eq $extra)
}

function Update-ModsPrereqBanner($App) {
    $e = $App.El
    if (Test-UiModsLive $App) {
        if (-not [bool]$App.ModsPageApply -and -not (Test-ModsPageSnapshotReady $App)) {
            if (Get-Command -Name Start-UiModsPageLoad -CommandType Function -ErrorAction SilentlyContinue) { Start-UiModsPageLoad $App }
            return
        }
        if (Test-ModsPageSnapshotReady $App) { $st = $App.ModsPageSnapshot.Prereq }
        else { $st = Get-ModPrerequisitesStatus ([string]$App.Settings.Exe) }
    } else {
        $st = Get-ModPrerequisitesStatus ([string]$App.Settings.Exe)
    }
    $viseVer = ""
    $hookVer = ""
    $viseMan = Get-InstalledModManifest "vise"
    if ($null -ne $viseMan) { $viseVer = [string]$viseMan.Version }
    $hookMan = Get-InstalledModManifest "vicehook"
    if ($null -ne $hookMan) { $hookVer = [string]$hookMan.Version }
    if ($hookVer -eq "" -and (Test-RebarViseHostsViceHook)) {
        $bundle = [IO.Path]::Combine((Get-RebarViseStoreDir), "vise-bundle.json")
        if ([IO.File]::Exists($bundle)) {
            try { $hookVer = [string](Read-JsonFile $bundle).vicehook_abi } catch { $hookVer = "" }
        }
    }
    $busy = ""
    if ($App.ContainsKey("ModsPrereqUpdating")) { $busy = [string]$App.ModsPrereqUpdating }
    $viseUpdate = $false
    $hookUpdate = $false
    if (Get-Command -Name Get-InstalledModUpdateRow -CommandType Function -ErrorAction SilentlyContinue) {
        $viseRow = Get-InstalledModUpdateRow $App "vise"
        $viseUpdate = ($null -ne $viseRow -and [bool]$viseRow.HasUpdate)
        if (-not (Test-RebarViseHostsViceHook)) {
            $hookRow = Get-InstalledModUpdateRow $App "vicehook"
            $hookUpdate = ($null -ne $hookRow -and [bool]$hookRow.HasUpdate)
        }
    }
    if ($e.ContainsKey("ModsViseStatus")) {
        $viseText = if ($st.ViseInstalled) { "VISE: Ready" } elseif ($st.ProxyConflict) { "VISE: Conflict" } else { "VISE: Not installed" }
        if ($st.ViseInstalled -and $viseVer -ne "") { $viseText = "$viseText  $viseVer" }
        $e.ModsViseStatus.Text = $viseText
        $e.ModsViseStatus.Foreground = Get-UiBrush $App $(if ($st.ViseInstalled) { "Ok" } elseif ($st.ProxyConflict) { "Bad" } else { "Muted" })
    }
    if ($e.ContainsKey("ModsViseInstallBtn")) {
        if ($busy -eq "vise") {
            $e.ModsViseInstallBtn.Visibility = "Visible"
            $e.ModsViseInstallBtn.Content = "Updating"
            $e.ModsViseInstallBtn.IsEnabled = $false
        } elseif (-not [bool]$st.ViseInstalled) {
            $e.ModsViseInstallBtn.Visibility = "Visible"
            $e.ModsViseInstallBtn.Content = "Install VISE"
            $e.ModsViseInstallBtn.IsEnabled = ($busy -eq "")
        } elseif ($viseUpdate) {
            $e.ModsViseInstallBtn.Visibility = "Visible"
            $e.ModsViseInstallBtn.Content = "Update VISE"
            $e.ModsViseInstallBtn.IsEnabled = ($busy -eq "")
        } else {
            $e.ModsViseInstallBtn.Visibility = "Collapsed"
        }
    }
    if ($e.ContainsKey("ModsViceHookStatus")) {
        $hookText = if ($st.ViceHookReady) { "ViceHook: Ready" } else { "ViceHook: Not installed" }
        if ($st.ViceHookReady -and $hookVer -ne "") { $hookText = "$hookText  $hookVer" }
        elseif ($st.ViceHookReady -and (Test-RebarViseHostsViceHook)) { $hookText = "ViceHook: Ready  included with VISE" }
        $e.ModsViceHookStatus.Text = $hookText
        $e.ModsViceHookStatus.Foreground = Get-UiBrush $App $(if ($st.ViceHookReady) { "Ok" } else { "Muted" })
    }
    if ($e.ContainsKey("ModsViceHookInstallBtn")) {
        if ($busy -eq "vicehook") {
            $e.ModsViceHookInstallBtn.Visibility = "Visible"
            $e.ModsViceHookInstallBtn.Content = "Updating"
            $e.ModsViceHookInstallBtn.IsEnabled = $false
        } elseif (-not [bool]$st.ViceHookReady) {
            $e.ModsViceHookInstallBtn.Visibility = "Visible"
            $e.ModsViceHookInstallBtn.Content = "Install ViceHook"
            $e.ModsViceHookInstallBtn.IsEnabled = ($busy -eq "")
        } elseif ($hookUpdate) {
            $e.ModsViceHookInstallBtn.Visibility = "Visible"
            $e.ModsViceHookInstallBtn.Content = "Update ViceHook"
            $e.ModsViceHookInstallBtn.IsEnabled = ($busy -eq "")
        } else {
            $e.ModsViceHookInstallBtn.Visibility = "Collapsed"
        }
    }
    if ($e.ContainsKey("ModsPrereqStatus")) {
        $vise = if ($st.ViseInstalled) { "VISE: Ready" } elseif ($st.ProxyConflict) { "VISE: Conflict" } else { "VISE: Not installed" }
        $vh = if ($st.ViceHookReady) { "ViceHook: Ready" } else { "ViceHook: Not installed" }
        $e.ModsPrereqStatus.Text = "$vise   |   $vh"
    }
}

function Get-UiLoaderUpdateTarget([string]$Id) {
    $name = if ($Id -ieq "vicehook") { "ViceHook ASI Loader" } else { "VISE Plugin Loader" }
    $man = Get-InstalledModManifest $Id
    $ver = if ($null -ne $man) { [string]$man.Version } else { "" }
    [pscustomobject]@{ Id = $Id; Name = $name; Version = $ver; Kind = $Id.ToLowerInvariant(); Mod = $null; Enabled = $true }
}

function Start-UiLoaderUpdate($App, [string]$Id) {
    if ($App.ContainsKey("ModsPrereqUpdating") -and [string]$App.ModsPrereqUpdating -ne "") { return }
    $App.ModsPrereqUpdating = $Id.ToLowerInvariant()
    Update-ModsPrereqBanner $App
    $exe = [string]$App.Settings.Exe
    $game = [string]$App.Folders.GameDir
    $data = [string]$App.Folders.DataDir
    $target = Get-UiLoaderUpdateTarget $Id
    $script = @'
param($Target, $ExePath, $GameDir, $DataDir)
Update-InstalledModFromRelease $Target $ExePath $GameDir $DataDir
'@
    $jobArgs = New-Object object[] 4
    $jobArgs[0] = $target
    $jobArgs[1] = $exe
    $jobArgs[2] = $game
    $jobArgs[3] = $data
    $label = if ($Id -ieq "vicehook") { "ViceHook" } else { "VISE" }
    Set-Status $App "Updating $label..." "info"
    try {
        [void](Start-UiJob $App "install-loader-update" $script $jobArgs "Complete-UiPrereqInstall")
    } catch {
        $App.ModsPrereqUpdating = ""
        Update-ModsPrereqBanner $App
        Set-Status $App "Update failed: $($_.Exception.Message)" "bad"
    }
}

function Invoke-UiModsInstallVise($App, $Control, $Info) {
    $exe = [string]$App.Settings.Exe
    if ($exe -eq "" -or -not [IO.File]::Exists($exe)) {
        Set-Status $App "Select a build on the Play page before installing VISE." "warn"
        return
    }
    $st = Get-ModPrerequisitesStatus $exe
    if ([bool]$st.ViseInstalled) {
        $row = $null
        if (Get-Command -Name Get-InstalledModUpdateRow -CommandType Function -ErrorAction SilentlyContinue) { $row = Get-InstalledModUpdateRow $App "vise" }
        if ($null -eq $row -or -not [bool]$row.HasUpdate) { return }
        Start-UiLoaderUpdate $App "vise"
        return
    }
    Set-Status $App "Installing VISE plugin loader..." "info"
    [void](Start-UiJob $App "install-vise" 'param($exePath) Install-VisePrerequisite $exePath' @($exe) "Complete-UiPrereqInstall")
}

function Invoke-UiModsInstallViceHook($App, $Control, $Info) {
    $exe = [string]$App.Settings.Exe
    $st = Get-ModPrerequisitesStatus $exe
    if ([bool]$st.ViceHookReady) {
        if (Test-RebarViseHostsViceHook) { return }
        $row = $null
        if (Get-Command -Name Get-InstalledModUpdateRow -CommandType Function -ErrorAction SilentlyContinue) { $row = Get-InstalledModUpdateRow $App "vicehook" }
        if ($null -eq $row -or -not [bool]$row.HasUpdate) { return }
        Start-UiLoaderUpdate $App "vicehook"
        return
    }
    $target = Get-RebarModsRoot
    Set-Status $App "Installing ViceHook ASI loader..." "info"
    [void](Start-UiJob $App "install-vicehook" 'param($dir) Install-ViceHookPrerequisite $dir' @($target) "Complete-UiPrereqInstall")
}

function Complete-UiPrereqInstall($App, $Result, [string]$ErrorText) {
    $updated = ""
    if ($App.ContainsKey("ModsPrereqUpdating")) { $updated = [string]$App.ModsPrereqUpdating }
    if ($App.ContainsKey("ModsPrereqUpdating")) { $App.ModsPrereqUpdating = "" }
    if ($ErrorText -ne "") {
        Update-ModsPrereqBanner $App
        $what = if ($updated -ne "") { "Update" } else { "Install" }
        Set-Status $App "Prerequisite $($what.ToLowerInvariant()) failed: $ErrorText" "bad"
        [void](Show-RebarDialog -Owner $App.Window -Title "$what Failed" -Kind "warn" -Message $ErrorText)
        return
    }
    if ($updated -ne "" -and $null -ne $Result -and (Get-Command -Name Set-UiInstalledModUpdated -CommandType Function -ErrorAction SilentlyContinue)) {
        Set-UiInstalledModUpdated $App $Result
        if ($updated -eq "vicehook") {
            Set-UiInstalledModUpdated $App ([pscustomobject]@{ Id = "vicehook"; Tag = [string]$Result.Tag })
        }
    }
    Request-UiModsSync $App
    Update-ModsPrereqBanner $App
    Update-ModsView $App -SkipSync -Force
    if ($updated -eq "vise") {
        $tag = if ($null -ne $Result) { [string]$Result.Tag } else { "" }
        Set-Status $App $(if ($tag -ne "") { "VISE updated to $tag." } else { "VISE updated." }) "ok"
    } elseif ($updated -eq "vicehook") {
        $tag = if ($null -ne $Result) { [string]$Result.Tag } else { "" }
        Set-Status $App $(if ($tag -ne "") { "ViceHook updated to $tag." } else { "ViceHook updated." }) "ok"
    } else {
        Set-Status $App "Mod loader installed and ready." "ok"
    }
}

# ---------------------------------------------------------------- INI Editor UI Handlers (Visual + Raw)

function Get-ModsIniListSignature($Inis) {
    $bits = foreach ($ini in @($Inis)) {
        $ticks = 0
        try { $ticks = ([IO.File]::GetLastWriteTimeUtc([string]$ini.Path)).Ticks } catch { }
        "{0}|{1}" -f [string]$ini.Path, $ticks
    }
    (@($bits) -join ";")
}

function Update-ModsIniPicker($App, [switch]$Force) {
    $e = $App.El
    if (-not $e.ContainsKey("ModsIniPicker")) { return }
    if (Test-UiModsLive $App) {
        if (-not [bool]$App.ModsPageApply) {
            if ($Force) { $App.ModsPageSnapshotStale = $true }
            if (-not (Test-ModsPageSnapshotReady $App)) {
                if (Get-Command -Name Start-UiModsPageLoad -CommandType Function -ErrorAction SilentlyContinue) { Start-UiModsPageLoad $App -Force:$Force }
                return
            }
        }
        if (Test-ModsPageSnapshotReady $App) { $inis = @($App.ModsPageSnapshot.Inis) }
        else { $inis = @(Get-ModIniFiles ([string]$App.Settings.Exe) ([string]$App.Settings.ModsDir)) }
    } else {
        $inis = @(Get-ModIniFiles ([string]$App.Settings.Exe) ([string]$App.Settings.ModsDir))
    }
    $sig = Get-ModsIniListSignature $inis
    if (-not $Force -and $App.ContainsKey("ModsIniListSig") -and [string]$App.ModsIniListSig -eq $sig -and $e.ModsIniPicker.Items.Count -gt 0) {
        if (Get-Command -Name Test-ModsEditorDirty -CommandType Function -ErrorAction SilentlyContinue) {
            if (Test-ModsEditorDirty $App) { return }
        }
        return
    }
    $App.ModsIniListSig = $sig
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
        if ($e.ContainsKey("ModsIniEditor")) { $e.ModsIniEditor.Text = $text }
        Render-ModsIniVisual $App $text
        Set-ModsIniMode $App ([string]$App.ModsIniMode)
        # The visual editor rewrites "key=value" as "key = value". That is the loaded text, not an edit.
        # Comparing it with the file made every open config look dirty, so the mod cards never redrew
        # after an update check.
        $baseline = $text
        try {
            if ([string]$App.ModsIniMode -eq "visual") {
                $shown = Read-ModsIniVisualText $App
                if ($null -ne $shown) { $baseline = [string]$shown }
            } elseif ($e.ContainsKey("ModsIniEditor")) {
                $baseline = [string]$e.ModsIniEditor.Text
            }
        } catch { }
        $App.ModsIniOriginalText = $baseline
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
            $tb.Height = 36
            $tb.MinHeight = 36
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
        [void](Save-ModIniFile $p $text ([string]$App.Settings.Exe))
        Request-UiModsSync $App
        $App.ModsIniOriginalText = $text
        if ($App.El.ContainsKey("ModsIniEditor")) { $App.El.ModsIniEditor.Text = $text }
        Update-ModsIniPicker $App -Force
        Update-ModsView $App -SkipSync -Force
        Update-ModsPrereqBanner $App
        Set-Status $App "Config saved." "ok"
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
    $target = Get-RebarModsRoot
    $name = [IO.Path]::GetFileNameWithoutExtension($dlg.FileName)
    try {
        $res = Install-ModArchiveOrFile $dlg.FileName $target $name $name "local" "local" $false "" $false
        Request-UiModsSync $App
        Update-ModsView $App -SkipSync -Force
        Update-ModsIniPicker $App -Force
        Update-ModsCatalogList $App
        Set-Status $App "Installed $(Get-RebarFriendlyName ([string]$res.Name))." "ok"
    } catch {
        Set-Status $App "Install blocked: $($_.Exception.Message)" "bad"
        [void](Show-RebarDialog -Owner $App.Window -Title "Mod Install Blocked" -Kind "warn" -Message $_.Exception.Message)
    }
}

# ---------------------------------------------------------------- Unified Catalog UI (Featured Strip + Search + Source/Category Pills)

function Start-UiModsCatalogLoad($App, [switch]$Force, [switch]$Prefetch) {
    # -Prefetch: opening the Mods page starts this, so the catalog is fetched (and its cards built)
    # while the user is still on Installed, and the Catalog tab opens with the full results.
    if ([bool]$App.ModsCatalogLoading) { return }
    if (-not $Force -and [bool]$App.ModsCatalogLoaded -and $null -ne $App.UnifiedModsCatalog -and $null -ne $App.UnifiedModsCatalog.PSObject.Properties["Mods"]) {
        if (-not $Prefetch) { Update-ModsCatalogList $App }
        elseif (-not [bool]$App.ModsCatalogFresh) { Request-ModsCatalogPrerender $App }
        return
    }
    $App.ModsCatalogLoading = $true
    # Keep the cards already on screen. The new results replace them when the fetch finishes.
    $haveCards = $App.El.ContainsKey("ModsCatalogRows") -and $App.El.ModsCatalogRows.Children.Count -gt 0
    if ($App.El.ContainsKey("ModsCatalogCount")) {
        $App.El.ModsCatalogCount.Text = if ($haveCards) { "Refreshing catalog. Showing the current results." } else { "Loading live mod catalog..." }
    }
    if ($App.El.ContainsKey("ModsCatalogRefresh")) { $App.El.ModsCatalogRefresh.IsEnabled = $false }
    if ([bool]$App.Headless) {
        $App.UnifiedModsCatalog = Build-UnifiedModsCatalog $null @()
        $App.ModsCatalogLoading = $false
        $App.ModsCatalogLoaded = $true
        if ($App.El.ContainsKey("ModsCatalogRefresh")) { $App.El.ModsCatalogRefresh.IsEnabled = $true }
        Update-ModsCatalogList $App
        return
    }
    if (-not $Prefetch) { Set-Status $App "Loading mod catalog..." "info" }
    [void](Start-UiJob $App "mods-catalog" 'param() Get-UnifiedModsCatalogLive' @() "Complete-UiModsCatalogLoad")
}

function Request-ModsCatalogPrerender($App) {
    # Keep the catalog data ready, and build the cards only while the Catalog tab is on screen.
    # Building them in the background interrupts Installed and the rest of the window.
    if ([bool]$App.Headless -or $null -eq $App.Root) { return }
    if ([string]$App.Page -ne "Mods" -or [string]$App.ModsSubTab -ne "Catalog") { return }
    $App.Root.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::ApplicationIdle, [Action]{
        $a = Get-RebarApp
        if ($null -eq $a -or [bool]$a.ModsCatalogLoading -or [bool]$a.ModsCatalogFresh) { return }
        if ([string]$a.Page -ne "Mods" -or [string]$a.ModsSubTab -ne "Catalog") { return }
        Update-ModsCatalogList $a
    }) | Out-Null
}

function Complete-UiModsCatalogLoad($App, $Result, [string]$ErrorText) {
    $App.ModsCatalogLoading = $false
    $App.ModsCatalogLoaded = $true
    if ($App.El.ContainsKey("ModsCatalogRefresh")) { $App.El.ModsCatalogRefresh.IsEnabled = $true }
    $watching = ([string]$App.Page -eq "Mods" -and [string]$App.ModsSubTab -eq "Catalog")
    $failed = ($ErrorText -ne "" -or $null -eq $Result -or $null -eq $Result.PSObject.Properties["Mods"])
    if ($failed) {
        if ($null -eq $App.UnifiedModsCatalog -or $null -eq $App.UnifiedModsCatalog.PSObject.Properties["Mods"]) { $App.UnifiedModsCatalog = Build-UnifiedModsCatalog $null @() }
    } else {
        $App.UnifiedModsCatalog = $Result
    }
    if ($watching -or [bool]$App.Headless) { Update-ModsCatalogList $App } else { Request-ModsCatalogPrerender $App }
    if (-not [bool]$App.Headless -and [string]$App.Page -eq "Mods" -and -not [bool]$App.ModsUpdateSawCatalog) {
        # The first check can run before the catalog arrives, so catalog mods have no update source yet.
        # Check once more after the catalog is in. Later catalog refreshes leave a finished check alone.
        $App.ModsUpdateSawCatalog = $true
        $App.ModsUpdateChecked = $false
        Start-UiModsUpdateCheck $App -Force
    }
    # The status line is for the page the user is looking at: a prefetch stays quiet.
    if (-not $watching) { return }
    if ($failed) { Set-Status $App "Showing curated mods (live catalog unreachable)." "warn" }
    else { Set-Status $App "Loaded $($Result.Mods.Count) mods." "ok" }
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
    $installing = Test-CatalogModInstalling $App ([string]$Mod.Id)
    if ($installing) {
        $bAct.Content = "Installing"
        $bAct.IsEnabled = $false
    } elseif ($IsInstalled) {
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
        $bRem.IsEnabled = -not $installing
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
    if ([bool](Get-CatalogProp $Mod "Recommended" $false)) {
        [void]$titleRow.Children.Add((New-ModBadgePill $App "RECOMMENDED" "Pink" "PinkSoft"))
    }
    if ([string](Get-CatalogProp $Mod "ForkOf" "") -ne "") {
        [void]$titleRow.Children.Add((New-ModBadgePill $App "FORK" "Teal" "TealSoft"))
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

    $forkOf = [string](Get-CatalogProp $Mod "ForkOf" "")
    if ($forkOf -ne "") {
        $forkLine = New-Object System.Windows.Controls.TextBlock
        $forkName = [string](Get-CatalogProp $Mod "ForkOfName" "")
        if ($forkName -eq "") { $forkName = $forkOf }
        $forkLine.Text = "Fork of $forkName"
        $forkLine.FontSize = 11
        $forkLine.Foreground = Get-UiBrush $App "Teal"
        $forkLine.Margin = New-Object System.Windows.Thickness(0, 2, 0, 0)
        [void]$info.Children.Add($forkLine)
    }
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
    # Fresh = the cards on screen are built from the data, filters and installed mods as they are now
    # (Show-ModsSubTab then does not rebuild them); Update-ModsView and a new load clear it.
    $App.ModsCatalogFresh = $false
    Set-CatalogPillHighlights $App

    $cat = $App.UnifiedModsCatalog
    if ($null -eq $cat -or $null -eq $cat.PSObject.Properties["Mods"]) {
        $cat = Build-UnifiedModsCatalog $null @()
        $App.UnifiedModsCatalog = $cat
    }

    $q = if ($e.ContainsKey("ModsCatalogSearch")) { ([string]$e.ModsCatalogSearch.Text).Trim() } else { "" }
    $src = if ([string]$App.ModsCatalogSource -ne "") { [string]$App.ModsCatalogSource } else { "all" }
    $cf = if ([string]$App.ModsCatalogCategory -ne "") { [string]$App.ModsCatalogCategory } else { "all" }
    $vOnly = if ($e.ContainsKey("ModsCatalogVerifiedOnly")) { [bool]$e.ModsCatalogVerifiedOnly.IsChecked } else { $false }

    # Featured Curated strip: visible on clean default browse (All + All + no search)
    $showFeatured = ($q -eq "" -and $src -eq "all" -and $cf -eq "all" -and -not $vOnly)
    if ($e.ContainsKey("ModsFeaturedCard")) {
        $e.ModsFeaturedCard.Visibility = if ($showFeatured) { "Visible" } else { "Collapsed" }
    }
    # Build the replacement cards first so the cards already on screen stay up until the new set is ready.
    if ($showFeatured -and $e.ContainsKey("ModsFeaturedGrid")) {
        $fg = $e.ModsFeaturedGrid
        $featuredCards = New-Object System.Collections.Generic.List[object]
        foreach ($fm in @($cat.Mods | Where-Object { $_.Featured } | Select-Object -First 6)) {
            $isInst = Test-CatalogModInstalled $App $fm.Id
            $featuredCards.Add((New-CatalogModCard $App $fm $isInst $true))
        }
        $fg.Children.Clear()
        foreach ($card in $featuredCards) { [void]$fg.Children.Add($card) }
    }

    $items = @(Get-FilteredUnifiedMods $cat $q $src $cf $vOnly)
    if ($e.ContainsKey("ModsCatalogCount")) {
        if ([bool]$App.ModsCatalogLoading) {
            $e.ModsCatalogCount.Text = "Refreshing catalog. Showing $($items.Count) mods."
        } else {
            $e.ModsCatalogCount.Text = "Showing $($items.Count) of $($cat.Mods.Count) mods"
        }
    }

    $panel = $e.ModsCatalogRows
    $nextRows = New-Object System.Collections.Generic.List[object]
    if ($items.Count -eq 0) {
        $none = New-Object System.Windows.Controls.TextBlock
        $none.Text = "No mods match your current search or filter."
        $none.Foreground = Get-UiBrush $App "Dim"
        $none.Margin = New-Object System.Windows.Thickness(2, 10, 2, 10)
        $nextRows.Add($none)
        $panel.Children.Clear()
        foreach ($row in $nextRows) { [void]$panel.Children.Add($row) }
        $App.ModsCatalogFresh = (-not [bool]$App.ModsCatalogLoading)
        return
    }

    $limit = if ($App.ContainsKey("ModsCatalogLimit") -and [int]$App["ModsCatalogLimit"] -gt 0) { [int]$App["ModsCatalogLimit"] } else { 80 }
    foreach ($m in ($items | Select-Object -First $limit)) {
        $isInst = Test-CatalogModInstalled $App $m.Id
        $nextRows.Add((New-CatalogModCard $App $m $isInst $false))
    }
    if ($items.Count -gt $limit) {
        $more = New-Object System.Windows.Controls.Button
        $more.Content = "Show all $($items.Count) mods"
        $more.Height = 30; $more.MinHeight = 30; $more.Padding = New-Object System.Windows.Thickness(14, 0, 14, 0)
        $more.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
        $more.Margin = New-Object System.Windows.Thickness(0, 6, 0, 6)
        Add-UiHandler $more "Click" "Invoke-UiModsCatalogShowAll"
        $nextRows.Add($more)
    }
    $panel.Children.Clear()
    foreach ($row in $nextRows) { [void]$panel.Children.Add($row) }
    $App.ModsCatalogFresh = (-not [bool]$App.ModsCatalogLoading)
}

function Invoke-UiModsCatalogShowAll($App, $Control, $Info) {
    $App["ModsCatalogLimit"] = 1000
    Update-ModsCatalogList $App
}

function Test-CatalogModInstalling($App, [string]$Id) {
    if ($null -eq $App -or -not $App.ContainsKey("ModsCatalogInstalling") -or $null -eq $App.ModsCatalogInstalling) { return $false }
    $key = ([string]$Id).ToLowerInvariant()
    if ($key -eq "") { return $false }
    return [bool]$App.ModsCatalogInstalling.ContainsKey($key)
}

function Get-UiCatalogButtons($Node) {
    $found = New-Object System.Collections.Generic.List[object]
    if ($null -eq $Node) { return $found }
    if ($Node -is [System.Windows.Controls.Button]) { $found.Add($Node); return $found }
    $kids = @()
    if ($Node -is [System.Windows.Controls.Panel]) { $kids = @($Node.Children) }
    elseif ($Node -is [System.Windows.Controls.Border] -and $null -ne $Node.Child) { $kids = @($Node.Child) }
    elseif ($Node -is [System.Windows.Controls.ContentControl] -and $null -ne $Node.Content) { $kids = @($Node.Content) }
    foreach ($kid in $kids) {
        foreach ($btn in @(Get-UiCatalogButtons $kid)) { $found.Add($btn) }
    }
    return $found
}

function Set-UiCatalogModInstalling($App, [string]$Id, [bool]$Installing) {
    if ($null -eq $App) { return }
    if (-not $App.ContainsKey("ModsCatalogInstalling") -or $null -eq $App.ModsCatalogInstalling) { $App.ModsCatalogInstalling = @{} }
    $key = ([string]$Id).ToLowerInvariant()
    if ($key -eq "") { return }
    if ($Installing) { $App.ModsCatalogInstalling[$key] = $true }
    elseif ($App.ModsCatalogInstalling.ContainsKey($key)) { $App.ModsCatalogInstalling.Remove($key) }
    if ($null -eq $App.El) { return }
    foreach ($panelName in @("ModsCatalogRows", "ModsFeaturedGrid")) {
        if (-not $App.El.ContainsKey($panelName)) { continue }
        foreach ($card in @($App.El[$panelName].Children)) {
            foreach ($btn in @(Get-UiCatalogButtons $card)) {
                if ([string]$btn.Tag -ine $Id) { continue }
                $label = [string]$btn.Content
                if ($label -eq "Uninstall") {
                    $btn.IsEnabled = -not $Installing
                } elseif ($Installing) {
                    $btn.Content = "Installing"
                    $btn.IsEnabled = $false
                }
            }
        }
    }
}

function Update-UiCatalogInstalledCard($App, $Mod) {
    # Replace the one card that finished installing so its button leaves Installing
    # before the rest of the catalog is rebuilt.
    if ($null -eq $App -or $null -eq $Mod -or $null -eq $App.El) { return $false }
    $id = [string]$Mod.Id
    if ($id -eq "") { return $false }
    $installed = Test-CatalogModInstalled $App $id
    $found = $false
    foreach ($panelName in @("ModsCatalogRows", "ModsFeaturedGrid")) {
        if (-not $App.El.ContainsKey($panelName)) { continue }
        $panel = $App.El[$panelName]
        $compact = ($panelName -eq "ModsFeaturedGrid")
        for ($i = 0; $i -lt $panel.Children.Count; $i++) {
            $card = $panel.Children[$i]
            $hit = $false
            foreach ($btn in @(Get-UiCatalogButtons $card)) {
                if ([string]$btn.Tag -ieq $id) { $hit = $true; break }
            }
            if (-not $hit) { continue }
            $panel.Children.RemoveAt($i)
            $panel.Children.Insert($i, (New-CatalogModCard $App $Mod $installed $compact))
            $found = $true
            break
        }
    }
    return $found
}

function Clear-UiCatalogModInstalling($App, $Result) {
    if ($null -eq $App) { return }
    if (-not $App.ContainsKey("ModsCatalogInstalling") -or $null -eq $App.ModsCatalogInstalling) { $App.ModsCatalogInstalling = @{} }
    $id = ""
    if ($null -ne $Result -and $null -ne $Result.PSObject.Properties["Mod"] -and $null -ne $Result.Mod) {
        $id = [string]$Result.Mod.Id
    }
    if ($id -ne "") {
        Set-UiCatalogModInstalling $App $id $false
        return
    }
    $running = @{}
    if ($null -ne $App.Jobs) {
        foreach ($job in @($App.Jobs.ToArray())) {
            $name = [string]$job.Name
            if ($name.StartsWith("install-mod-") -and $name -ne "install-mod-update") {
                $running[$name.Substring("install-mod-".Length).ToLowerInvariant()] = $true
            }
        }
    }
    foreach ($key in @($App.ModsCatalogInstalling.Keys)) {
        if (-not $running.ContainsKey([string]$key)) { $App.ModsCatalogInstalling.Remove($key) }
    }
}

function Invoke-UiCatalogModInstall($App, $Control, $Info) {
    $cat = $App.UnifiedModsCatalog
    if ($null -eq $cat) { return }
    $id = [string]$Control.Tag
    $mod = @($cat.Mods | Where-Object { $_.Id -eq $id }) | Select-Object -First 1
    if ($null -eq $mod) { return }
    if (Test-CatalogModInstalling $App ([string]$mod.Id)) { return }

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
    $needsBuild = ([string]$mod.TargetKind -eq "plugins" -or [string]$mod.TargetKind -eq "discord-rpc" -or [string]$mod.Prereq -eq "vise")
    if ($needsBuild -and ($exePath -eq "" -or -not [IO.File]::Exists($exePath))) {
        Set-Status $App "Select a build on the Play page before installing $($mod.Name)." "warn"
        return
    }
    if ([string]$mod.TargetKind -eq "gamedir" -and ($gameDir -eq "" -or -not [IO.Directory]::Exists($gameDir))) {
        Set-Status $App "Set your Game folder in Settings before installing $($mod.Name)." "warn"
        return
    }

    Set-UiCatalogModInstalling $App ([string]$mod.Id) $true
    Set-Status $App "Downloading and installing $($mod.Name)..." "info"
    $script = @'
param($Mod, $ExePath, $GameDir, $DataDir, $HomeDir)
$modsDir = Get-RebarModsRoot
if ([string]$Mod.Prereq -eq "vise" -or [string]$Mod.Id -eq "leonida-exchange") {
    [void](Install-VisePrerequisite $ExePath -SkipSync)
} elseif ([string]$Mod.Prereq -eq "vicehook") {
    [void](Install-ViceHookPrerequisite $modsDir)
}
if ([string]$Mod.TargetKind -eq "discord-rpc" -or [string]$Mod.Id -eq "gta-vi-rich-presence") {
    $rpc = Install-GtaViRichPresence $ExePath $DataDir
    return [pscustomobject]@{ Ok = $true; FallbackBrowser = $false; Mod = $Mod; Tag = [string]$rpc.Version; FileCount = @($rpc.Files).Count; Message = "" }
}
$asset = Get-ModReleaseAsset $Mod
if ($null -eq $asset) {
    return [pscustomobject]@{ Ok = $false; FallbackBrowser = $true; Mod = $Mod; Message = "No direct release package found." }
}
$tmp = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-moddl-" + [Guid]::NewGuid().ToString("N") + [IO.Path]::GetExtension($asset.Name))
try {
    $ProgressPreference = "SilentlyContinue"   # the progress bar makes a large download many times slower
    Invoke-WebRequest -Uri $asset.Url -OutFile $tmp -Headers @{ "User-Agent" = (Get-RebarUpdateUserAgent) } -UseBasicParsing -TimeoutSec 3600 -ErrorAction Stop
    $target = switch ([string]$Mod.TargetKind) {
        "plugins" { Get-RebarPluginsStoreDir }
        "gamedir" { $GameDir }
        default   { $modsDir }
    }
    $preserve = ([string]$Mod.TargetKind -eq "plugins" -or [string]$Mod.TargetKind -eq "gamedir")
    $res = Install-ModArchiveOrFile $tmp $target $Mod.Id $Mod.Name $asset.Tag $Mod.Source $false $asset.Sha256 $preserve $asset.Name $false $true
    $landed = if ($res.TargetDir) { [string]$res.TargetDir } else { $target }
    $extra = @(Install-ModCompanionFiles $asset $landed)
    if ($extra.Count -gt 0) {
        $res.Files = @($res.Files) + $extra
        [void](Save-ModManifest $Mod.Id $Mod.Name $asset.Tag $Mod.Source @($res.Files) $landed $false)
    }
    if ($Mod.Id -eq "truekeys" -and $DataDir -ne "") {
        [void](Set-VodkaBindingsEnabledForTrueKeys $DataDir $false)
    }
    return [pscustomobject]@{ Ok = $true; FallbackBrowser = $false; Mod = $Mod; Tag = $asset.Tag; FileCount = $res.Files.Count; Message = "" }
} finally {
    if ([IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } }
}
'@
    try {
        [void](Start-UiJob $App "install-mod-$($mod.Id)" $script @($mod, $exePath, $gameDir, $dataDir, $homeDir) "Complete-UiCatalogModInstall")
    } catch {
        Set-UiCatalogModInstalling $App ([string]$mod.Id) $false
        Update-ModsCatalogList $App
        Set-Status $App "Install failed: $($_.Exception.Message)" "bad"
    }
}

function Complete-UiCatalogModInstall($App, $Result, [string]$ErrorText) {
    # The finished card changes now. The rest of the catalog can refresh with the current cards still showing.
    Clear-UiCatalogModInstalling $App $Result
    $mod = $null
    if ($null -ne $Result -and $null -ne $Result.PSObject.Properties["Mod"]) { $mod = $Result.Mod }
    if ($ErrorText -ne "") {
        if (-not (Update-UiCatalogInstalledCard $App $mod)) { Update-ModsCatalogList $App }
        Set-Status $App "Install failed: $ErrorText" "bad"
        [void](Show-RebarDialog -Owner $App.Window -Title "Mod Install Failed" -Kind "warn" -Message $ErrorText)
        return
    }
    if ($null -eq $Result) {
        Update-ModsCatalogList $App
        return
    }
    if (-not [bool]$Result.Ok) {
        if (-not (Update-UiCatalogInstalledCard $App $mod)) { Update-ModsCatalogList $App }
        if ([bool]$Result.FallbackBrowser -and [string]$Result.Mod.ProjectUrl -match '^https?://') {
            try { [void][Diagnostics.Process]::Start([string]$Result.Mod.ProjectUrl) } catch { }
            Start-ModDownloadsWatch $App $Result.Mod
            Set-Status $App "$($Result.Mod.Name) has no one-click package (a standalone app, source only, or no release yet). Opened its page; a mod you download there installs automatically." "info"
        } else {
            Set-Status $App "Install failed: $($Result.Message)" "bad"
        }
        return
    }
    [void](Update-UiCatalogInstalledCard $App $mod)
    Request-UiModsSync $App
    Update-ModsPrereqBanner $App
    Update-ModsView $App -SkipSync -Force
    Update-ModsIniPicker $App -Force
    Update-ModsCatalogList $App
    if ([string]$Result.Mod.Id -eq "gta-vi-rich-presence") {
        Stop-RebarDiscordPresence
        $App.Settings.DiscordRpcEnabled = $false
        Save-AppSettings $App
        Update-SocialAndStorageUi $App
    }
    Set-Status $App "Installed $($Result.Mod.Name)." "ok"
}

function Invoke-UiCatalogModRemove($App, $Control, $Info) {
    $id = [string]$Control.Tag
    $n = Uninstall-ManagedMod $id ([string]$App.Settings.Exe) ([string]$App.Folders.DataDir)
    Request-UiModsSync $App
    Update-ModsPrereqBanner $App
    Update-ModsView $App -SkipSync -Force
    Update-ModsIniPicker $App -Force
    Update-ModsCatalogList $App
    Set-Status $App "Mod removed." "ok"
}

function Invoke-UiInstalledModRemoveFile($App, $Control, $Info) {
    $tag = $Control.Tag
    if ($null -eq $tag) { return }
    $manifestId = ""
    $filePath = ""
    $displayName = ""
    if ($tag -is [string]) {
        $filePath = [string]$tag
        $displayName = [IO.Path]::GetFileName($filePath)
    } else {
        $manifestId = [string]$tag.ManifestId
        $filePath = [string]$tag.Path
        $displayName = [string]$tag.Name
    }
    if ($displayName -eq "") { $displayName = "this mod" }
    $where = if ($manifestId -ne "") { "this build" } else { "your mods folder" }
    $ans = Show-RebarDialog -Owner $App.Window -Title "Uninstall Mod" -Kind "warn" `
        -Message "Remove '$displayName' from ${where}?" `
        -Buttons @("Uninstall", "Cancel")
    if ($ans -ne "Uninstall") { return }
    try {
        if ($manifestId -ne "") {
            [void](Uninstall-ManagedMod $manifestId ([string]$App.Settings.Exe) ([string]$App.Folders.DataDir))
        } elseif ([IO.File]::Exists($filePath)) {
            [IO.File]::Delete($filePath)
        }
        Request-UiModsSync $App
        Update-ModsPrereqBanner $App
        Update-ModsView $App -SkipSync -Force
        Update-ModsIniPicker $App -Force
        Update-ModsCatalogList $App
        Update-SocialAndStorageUi $App
        Set-Status $App "Removed $displayName." "ok"
    } catch {
        Set-Status $App "Could not uninstall ${displayName}: $($_.Exception.Message)" "bad"
    }
}
