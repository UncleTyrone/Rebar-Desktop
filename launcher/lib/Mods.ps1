# lib/Mods.ps1: the native mod library. rebar.exe loads every .dll and .asi in <exe folder>\..\mods,
# <exe folder>\mods and %LOCALAPPDATA%\rebar\mods (a file name found in an earlier folder shadows the
# same name in a later one; REBAR_NO_MODS=1 loads none). This lists those files and turns one off by
# parking it as <name>.off and back on by taking the .off away. Nothing is loaded into the launcher,
# nothing is deleted, only files found in a fresh scan are renamed. Functions only.

function Get-ModFileKinds { @(".dll", ".asi") }

function Get-ModFolders([string]$Exe, [string]$LocalAppData = "", [string]$ExtraModsDir = "") {
    # The folders rebar.exe searches, in its order, as @{ Path; Label; Exists }:
    # REBAR_MODS_DIR (when set), then <exe folder>\..\mods, <exe folder>\mods, %LOCALAPPDATA%\rebar\mods.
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
    if ($ExtraModsDir -ne "") { & $add $ExtraModsDir "extra mods folder (REBAR_MODS_DIR)" }
    if ($Exe -ne "") {
        $exeDir = [IO.Path]::GetDirectoryName($Exe)
        if ($exeDir) {
            $parent = [IO.Path]::GetDirectoryName($exeDir)
            if ($parent) { & $add ([IO.Path]::Combine($parent, "mods")) "beside the build's folder" }
            & $add ([IO.Path]::Combine($exeDir, "mods")) "next to rebar.exe"
        }
    }
    if ($LocalAppData -ne "") { & $add ([IO.Path]::Combine($LocalAppData, "rebar\mods")) "your profile (%LOCALAPPDATA%\rebar\mods)" }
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
        foreach ($file in ($files | Sort-Object)) {
            $leaf = [IO.Path]::GetFileName($file)
            $enabled = $true
            $name = $leaf
            if ($leaf.EndsWith(".off", [StringComparison]::OrdinalIgnoreCase)) { $enabled = $false; $name = $leaf.Substring(0, $leaf.Length - 4) }
            $ext = [IO.Path]::GetExtension($name).ToLowerInvariant()
            if ((Get-ModFileKinds) -notcontains $ext) { continue }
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
    # One line for the page: what rebar.exe will load.
    $all = @($Entries)
    $skip = " Skip mods is on (REBAR_NO_MODS=1): none of them loads."
    if ($all.Count -eq 0) { return $(if ($NoMods) { "No mods found." + $skip } else { "No mods found." }) }
    $load = @($all | Where-Object { $_.Enabled -and -not $_.Shadowed }).Count
    $off = @($all | Where-Object { -not $_.Enabled }).Count
    $shadow = @($all | Where-Object { $_.Shadowed }).Count
    $text = "$($all.Count) found: $load will load, $off off"
    if ($shadow -gt 0) { $text += ", $shadow hidden by a same-named file in an earlier folder" }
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
