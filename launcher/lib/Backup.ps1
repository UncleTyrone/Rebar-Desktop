# lib/Backup.ps1: the automatic save backup before each launch. Copies <DataDir>\<TITLEID>\saves
# (the whole tree) to <Root>\save-backups\<yyyyMMdd-HHmmss>\ with a manifest.json, skips the copy
# when the saves are the same as in the newest backup, and keeps the newest N backups.
# Restore-SaveBackup copies a backup back into the live saves tree while the game is closed.

function Get-BackupNamePattern {
    # <yyyyMMdd-HHmmss>, with -2, -3 ... when two backups share a second. Pruning only ever looks at
    # folders with such a name that also hold a manifest.json.
    '^\d{8}-\d{6}(-\d+)?$'
}

function Get-SavesManifestFiles([string]$SavesDir) {
    # path (relative to $SavesDir, with \), size and sha256 of every file under it.
    $prefix = $SavesDir.TrimEnd("\") + "\"
    $files = New-Object System.Collections.Generic.List[object]
    foreach ($f in [IO.Directory]::GetFiles($SavesDir, "*", [IO.SearchOption]::AllDirectories)) {
        $files.Add([pscustomobject]@{ path = $f.Substring($prefix.Length); size = (New-Object System.IO.FileInfo $f).Length; sha256 = (Get-FileSha256 $f) })
    }
    $files.ToArray()
}

function Get-ManifestKey($Files) {
    # One text for a file list, independent of order and of path case (Windows paths ignore case),
    # so two lists are the same exactly when their keys are equal.
    $lines = [string[]]@(@($Files) | ForEach-Object { "{0}|{1}|{2}" -f ([string]$_.path).ToLowerInvariant(), [long]$_.size, ([string]$_.sha256).ToLowerInvariant() })
    [Array]::Sort($lines, [StringComparer]::Ordinal)
    $lines -join "`n"
}

function Read-BackupManifest([string]$Dir) {
    # The file list in $Dir\manifest.json, or $null when it is missing, unreadable or malformed.
    $path = [IO.Path]::Combine($Dir, "manifest.json")
    if (-not [IO.File]::Exists($path)) { return $null }
    try { $json = Read-JsonFile $path } catch { return $null }
    if ($null -eq $json -or $null -eq $json.PSObject.Properties["files"]) { return $null }
    $files = @($json.files)
    foreach ($f in $files) {
        if ($null -eq $f -or $null -eq $f.PSObject.Properties["path"] -or $null -eq $f.PSObject.Properties["size"] -or $null -eq $f.PSObject.Properties["sha256"]) { return $null }
    }
    , $files
}

function Get-SaveBackups([string]$BackupsDir) {
    # Every backup (Name, Dir), newest first: folders named by Get-BackupNamePattern that hold a
    # manifest.json. Anything else in the folder is not a backup and is never touched.
    if (-not [IO.Directory]::Exists($BackupsDir)) { return @() }
    $found = foreach ($dir in [IO.Directory]::GetDirectories($BackupsDir)) {
        $name = [IO.Path]::GetFileName($dir)
        if ($name -notmatch (Get-BackupNamePattern)) { continue }
        if (-not [IO.File]::Exists([IO.Path]::Combine($dir, "manifest.json"))) { continue }
        $n = 1
        if ($name.Length -gt 15) { $n = [int]$name.Substring(16) }
        [pscustomobject]@{ Name = $name; Dir = $dir; Order = "{0}-{1:D9}" -f $name.Substring(0, 15), $n }
    }
    @($found | Sort-Object Order -Descending | Select-Object Name, Dir)
}

function Remove-OldSaveBackups([string]$BackupsDir, [int]$Keep, [string]$Protect = "") {
    # Deletes all but the newest $Keep backups and returns the names deleted. $Protect (the backup
    # just made, or the one the saves match) is never deleted and counts as one of $Keep: the order
    # is by the wall-clock name, so after the clock moves back the newest backup sorts as old.
    if ($Keep -lt 1) { throw "Keep at least one backup (got $Keep)." }
    $removed = New-Object System.Collections.Generic.List[string]
    $all = @(Get-SaveBackups $BackupsDir)
    $others = @($all | Where-Object { $_.Name -ne $Protect })
    if ($others.Count -lt $all.Count) { $Keep-- }
    foreach ($old in @($others | Select-Object -Skip $Keep)) {
        Remove-Item -LiteralPath $old.Dir -Recurse -Force
        $removed.Add($old.Name)
    }
    $removed.ToArray()
}

function Backup-Saves {
    # Backs the saves tree up and prunes. Returns Status (copied | unchanged | no saves), Folder
    # (the new backup, or the newest one when unchanged), Message (one line for the user) and
    # Pruned. Throws when the copy fails, after removing the half-written folder: the launch must
    # stop then, not go on without a backup. A failed prune is only reported in Message.
    param(
        [string]$SavesDir,
        [Parameter(Mandatory = $true)][string]$BackupsDir,
        [int]$Keep = 10,
        [string]$RunName = "",
        [datetime]$Now = (Get-Date)
    )
    $result = [pscustomobject]@{ Status = "no saves"; Folder = ""; Message = "no saves to back up"; Pruned = @() }
    if ([string]$SavesDir -eq "" -or -not [IO.Directory]::Exists($SavesDir)) { return $result }
    try { $files = @(Get-SavesManifestFiles $SavesDir) }
    catch { throw "The save backup failed: could not read the saves in $($SavesDir): $($_.Exception.Message)" }
    if ($files.Count -eq 0) { return $result }

    $newest = @(Get-SaveBackups $BackupsDir) | Select-Object -First 1
    $newestFiles = $null
    if ($null -ne $newest) { $newestFiles = Read-BackupManifest $newest.Dir }
    if ($null -ne $newestFiles -and (Get-ManifestKey $newestFiles) -ceq (Get-ManifestKey $files)) {
        $result.Status = "unchanged"; $result.Folder = $newest.Name; $result.Message = "saves unchanged since $($newest.Name)"
    } else {
        $stamp = $Now.ToString("yyyyMMdd-HHmmss")
        $name = $stamp
        $n = 1
        while ([IO.Directory]::Exists([IO.Path]::Combine($BackupsDir, $name))) { $n++; $name = "$stamp-$n" }
        $dir = [IO.Path]::Combine($BackupsDir, $name)
        try {
            [void][IO.Directory]::CreateDirectory($dir)
            $prefix = $SavesDir.TrimEnd("\") + "\"
            foreach ($sub in [IO.Directory]::GetDirectories($SavesDir, "*", [IO.SearchOption]::AllDirectories)) {
                [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($dir, $sub.Substring($prefix.Length)))
            }
            foreach ($f in $files) {
                $target = [IO.Path]::Combine($dir, $f.path)
                [IO.File]::Copy([IO.Path]::Combine($SavesDir, $f.path), $target)
                # The copy must be the file the manifest describes (it changed meanwhile, or the disk failed).
                if ((Get-FileSha256 $target) -ne $f.sha256) { throw "$($f.path) changed while it was copied." }
            }
            Write-JsonFile ([ordered]@{ run = $RunName; created = $Now.ToString("yyyy-MM-ddTHH:mm:ss"); files = $files }) ([IO.Path]::Combine($dir, "manifest.json"))
        } catch {
            $why = $_.Exception.Message
            try { if ([IO.Directory]::Exists($dir)) { Remove-Item -LiteralPath $dir -Recurse -Force } }
            catch { $why += " The half-written backup $dir could not be removed either: $($_.Exception.Message)" }
            throw "The save backup failed: $why"
        }
        $result.Status = "copied"; $result.Folder = $name; $result.Message = "saves backed up to save-backups\$name ($($files.Count) files)"
    }
    try { $result.Pruned = @(Remove-OldSaveBackups $BackupsDir $Keep $result.Folder) }
    catch { $result.Message += "; removing old backups failed: $($_.Exception.Message)" }
    if (@($result.Pruned).Count -gt 0) { $result.Message += "; removed $(@($result.Pruned).Count) old backup(s)" }
    $result
}

function Invoke-LaunchBackup($Settings, $Folders, [string]$RunName) {
    # The backup step of a launch. Returns Record (what result.json keeps: the backup folder's
    # name, "unchanged", "off" or "no saves") and Note (one line for the user). Throws when the
    # copy fails (Backup-Saves).
    if (-not $Settings.BackupOn) { return [pscustomobject]@{ Record = "off"; Note = "save backup off" } }
    $saves = Get-SavesDir ([string]$Folders.DataDir) (Get-TitleId ([string]$Folders.GameDir))
    $b = Backup-Saves -SavesDir $saves -BackupsDir (Get-RebarPaths $Folders).BackupsDir -Keep ([int]$Settings.BackupKeep) -RunName $RunName
    $record = $b.Status
    if ($b.Status -eq "copied") { $record = $b.Folder }
    [pscustomobject]@{ Record = $record; Note = $b.Message }
}

function Restore-SaveBackup {
    # Copies a backup folder's files (everything except manifest.json) back into the live saves
    # tree. Game must be closed. Returns Message. Throws on failure.
    param(
        [Parameter(Mandatory = $true)][string]$BackupDir,
        [Parameter(Mandatory = $true)][string]$SavesDir
    )
    if (-not [IO.Directory]::Exists($BackupDir)) { throw "Backup folder missing: $BackupDir" }
    if (-not [IO.File]::Exists([IO.Path]::Combine($BackupDir, "manifest.json"))) {
        throw "Not a Rebar backup (no manifest.json): $BackupDir"
    }
    if (@(Get-RunningRuntimeProcesses).Count -gt 0) {
        throw "Close the game (rebar.exe still running) before restoring saves."
    }
    if ([string]$SavesDir -eq "") { throw "Saves folder unknown (no title id / data dir)." }
    [void][IO.Directory]::CreateDirectory($SavesDir)
    $prefix = $BackupDir.TrimEnd("\") + "\"
    $copied = 0
    foreach ($f in [IO.Directory]::GetFiles($BackupDir, "*", [IO.SearchOption]::AllDirectories)) {
        $rel = $f.Substring($prefix.Length)
        if ([string]::Equals($rel, "manifest.json", [StringComparison]::OrdinalIgnoreCase)) { continue }
        $dest = [IO.Path]::Combine($SavesDir, $rel)
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest))
        [IO.File]::Copy($f, $dest, $true)
        $copied++
    }
    "Restored $copied file(s) from $(Split-Path -Leaf $BackupDir) into $SavesDir"
}
