# lib/Mods.ps1: the native mod library. rebar.exe loads every .dll and .asi in REBAR_MODS_DIR
# (the launcher points that at <Rebar folder>\mods) and beside rebar.exe. A file name
# found in an earlier folder shadows the same name in a later one; REBAR_NO_MODS=1 loads none.
# This lists those files and turns one off by parking it as <name>.off and back on by taking
# the .off away. Nothing is loaded into the launcher, nothing is deleted, only files found in
# a fresh scan are renamed. Functions only.

function Get-ModFileKinds { @(".dll", ".asi") }

function Get-RebarBuildOwnedDlls {
    # Runtime files that sit beside rebar.exe. They are not mods.
    @(
        "sdl3.dll", "dxgi.dll", "d3d12.dll", "d3d12core.dll", "dxcore.dll",
        "nvngx_dlss.dll", "nvngx_dlssd.dll", "nvngx_dlssg.dll",
        "sl.interposer.dll", "sl.common.dll", "sl.dlss.dll", "sl.dlss_g.dll", "sl.pcl.dll", "sl.reflex.dll"
    )
}

function Get-ModFolders([string]$Exe, [string]$LocalAppData = "", [string]$ExtraModsDir = "") {
    # The folders rebar.exe searches, in its order, as @{ Path; Label; Exists }:
    # an extra REBAR_MODS_DIR when the user set one, then <Rebar folder>\mods, then the build folder beside rebar.exe.
    if ($LocalAppData -eq "") { $LocalAppData = [Environment]::GetFolderPath("LocalApplicationData") }
    $list = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    $add = {
        param([string]$Path, [string]$Label)
        if ($Path -eq "") { return }
        try { $full = [IO.Path]::GetFullPath($Path).TrimEnd('\') } catch { return }
        if ($seen.ContainsKey($full.ToLowerInvariant())) { return }
        $seen[$full.ToLowerInvariant()] = $true
        $list.Add([pscustomobject]@{ Path = $full; Label = $Label; Exists = [IO.Directory]::Exists($full) })
    }
    if ($ExtraModsDir -ne "") { & $add $ExtraModsDir "extra mods folder" }
    if (Get-Command -Name Get-RebarModsRoot -CommandType Function -ErrorAction SilentlyContinue) {
        & $add (Get-RebarModsRoot) "Rebar mods"
    }
    if ($Exe -ne "") {
        $exeDir = [IO.Path]::GetDirectoryName($Exe)
        if ($exeDir) { & $add $exeDir "beside rebar.exe" }
    }
    $list.ToArray()
}

function Test-IsLinkedPath([string]$Path) {
    # A junction or symbolic link: never followed, never renamed.
    try { return (([IO.File]::GetAttributes($Path) -band [IO.FileAttributes]::ReparsePoint) -ne 0) } catch { return $false }
}

function Get-ModEntries($Folders) {
    # Every mod file in the folders, as @{ Name; Path; Folder; Kind; Enabled; Size; Shadowed; Duplicate }.
    # Name is the file name without .off. Shadowed: an enabled file of that name sits in an earlier
    # folder, so rebar.exe loads that one and not this. Duplicate: both Name and Name.off are in the
    # folder (turning it on would need the name to be free).
    $entries = New-Object System.Collections.Generic.List[object]
    $loadedNames = @{}
    foreach ($f in @($Folders)) {
        if (-not $f.Exists) { continue }
        $files = @()
        try { $files = @([IO.Directory]::GetFiles([string]$f.Path)) } catch { continue }
        $inFolder = @{}
        # VISE's own files are not mods: rebar.exe skips them here, and VISE starts from beside rebar.exe.
        $core = [IO.Path]::Combine([string]$f.Path, "vise_core.dll")
        $viseFiles = if ([IO.File]::Exists($core) -or [IO.File]::Exists("$core.off")) { @("xinput1_4.dll", "vise_core.dll", "vicehook.dll") } else { @() }
        foreach ($file in ($files | Sort-Object)) {
            $leaf = [IO.Path]::GetFileName($file)
            $enabled = $true
            $name = $leaf
            if ($leaf.EndsWith(".off", [StringComparison]::OrdinalIgnoreCase)) { $enabled = $false; $name = $leaf.Substring(0, $leaf.Length - 4) }
            $ext = [IO.Path]::GetExtension($name).ToLowerInvariant()
            if ((Get-ModFileKinds) -notcontains $ext) { continue }
            if ($viseFiles -contains $name.ToLowerInvariant()) { continue }
            if ([IO.File]::Exists([IO.Path]::Combine([string]$f.Path, "rebar.exe"))) {
                $owned = $name.ToLowerInvariant()
                if (((Get-RebarBuildOwnedDlls) -contains $owned) -or $owned.StartsWith("nvngx_") -or $owned.StartsWith("sl.")) { continue }
            }
            if (Test-IsLinkedPath $file) { continue }
            $size = 0L
            try { $size = ([IO.FileInfo]$file).Length } catch { }
            $key = $name.ToLowerInvariant()
            $dup = $inFolder.ContainsKey($key)
            $inFolder[$key] = $true
            $shadowed = $enabled -and $loadedNames.ContainsKey($key)
            $entries.Add([pscustomobject]@{
                Name = $name; Path = $file; Folder = [string]$f.Path; Kind = $ext.TrimStart('.')
                Enabled = $enabled; Size = $size; Shadowed = $shadowed; Duplicate = $dup
            })
        }
        foreach ($e in @($entries | Where-Object { $_.Folder -eq [string]$f.Path -and $_.Enabled })) { $loadedNames[$e.Name.ToLowerInvariant()] = $true }
    }
    $entries.ToArray()
}

function Set-ModEnabled($Folders, [string]$Path, [bool]$Enabled) {
    # Turns one mod file on or off by renaming it, after finding it again in a fresh scan (a path
    # that is not one of the scanned files is refused). Returns the new path. Throws with the reason.
    $match = @(Get-ModEntries $Folders | Where-Object { $_.Path -ieq $Path })
    if ($match.Count -eq 0) { throw "That file is not in a mods folder any more. Refresh the list." }
    $entry = $match[0]
    if ($entry.Enabled -eq $Enabled) { return $entry.Path }
    $target = if ($Enabled) { $entry.Path.Substring(0, $entry.Path.Length - 4) } else { $entry.Path + ".off" }
    if ([IO.File]::Exists($target) -or [IO.Directory]::Exists($target)) {
        throw "$([IO.Path]::GetFileName($target)) already exists in that folder; remove or rename one of the two first."
    }
    try { [IO.File]::Move($entry.Path, $target) }
    catch { throw "Could not rename $($entry.Name): $($_.Exception.Message)" }
    $target
}

function Get-ModsSummary($Entries, [bool]$NoMods) {
    # One line for the page: what Rebar will load.
    $all = @($Entries)
    $skip = " All mods are currently disabled."
    if ($all.Count -eq 0) { return $(if ($NoMods) { "No mods installed." + $skip } else { "No mods installed." }) }
    $load = @($all | Where-Object { $_.Enabled -and -not $_.Shadowed }).Count
    $off = @($all | Where-Object { -not $_.Enabled }).Count
    $shadow = @($all | Where-Object { $_.Shadowed }).Count
    $text = "$($all.Count) installed: $load active, $off disabled"
    if ($shadow -gt 0) { $text += ", $shadow shadowed" }
    $text += "."
    if ($NoMods) { $text += $skip }
    $text
}

function Format-ModSize([long]$Bytes) {
    $ci = [Globalization.CultureInfo]::InvariantCulture
    if ($Bytes -ge 1MB) { return (($Bytes / 1MB).ToString("0.0", $ci) + " MB") }
    if ($Bytes -ge 1KB) { return (($Bytes / 1KB).ToString("0", $ci) + " KB") }
    "$Bytes B"
}
