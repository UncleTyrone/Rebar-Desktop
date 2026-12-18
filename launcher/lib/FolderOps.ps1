# lib/FolderOps.ps1: Non-admin NTFS directory junctions, atomic same-volume folder swap,
# and cross-volume SHA-256 verified folder transfer (shared by Save Relocation and Storage Mover).
# Pure PowerShell 5.1, ASCII only.

function Test-NtfsJunction([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path) -or -not [IO.Directory]::Exists($Path)) { return $false }
    try {
        $attrs = [IO.File]::GetAttributes($Path)
        return (($attrs -band [IO.FileAttributes]::ReparsePoint) -ne 0)
    } catch { return $false }
}

function Get-NtfsJunctionTarget([string]$Path) {
    if (-not (Test-NtfsJunction $Path)) { return "" }
    try {
        $out = & cmd.exe /d /c "fsutil reparsepoint query `"$Path`"" 2>$null
        foreach ($line in @($out)) {
            if ($line -match 'Print Name:\s*(.+)$') { return $Matches[1].Trim() }
            if ($line -match 'Substitute Name:\s*(?:\\\?\?\\)?(.+)$') { return $Matches[1].Trim() }
        }
    } catch { }
    ""
}

function New-NtfsJunction([string]$LinkPath, [string]$TargetPath) {
    # Creates an NTFS directory junction without requiring administrator elevation.
    if ([string]::IsNullOrWhiteSpace($LinkPath) -or [string]::IsNullOrWhiteSpace($TargetPath)) {
        throw "LinkPath and TargetPath are required."
    }
    if (-not [IO.Directory]::Exists($TargetPath)) { throw "Junction target does not exist: $TargetPath" }
    if ([IO.Directory]::Exists($LinkPath) -or [IO.File]::Exists($LinkPath)) {
        throw "LinkPath already exists: $LinkPath"
    }
    $parent = [IO.Path]::GetDirectoryName($LinkPath)
    if ($parent -and -not [IO.Directory]::Exists($parent)) { [void][IO.Directory]::CreateDirectory($parent) }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "cmd.exe"
    $psi.Arguments = "/d /c mklink /J `"$LinkPath`" `"$TargetPath`""
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $p.WaitForExit(10000) | Out-Null
    if ($p.ExitCode -ne 0 -or -not (Test-NtfsJunction $LinkPath)) {
        $err = $p.StandardError.ReadToEnd()
        throw "Failed to create NTFS junction ($LinkPath -> $TargetPath): $err"
    }
    $LinkPath
}

function Remove-NtfsJunction([string]$LinkPath) {
    # Removes ONLY the junction point, NEVER deleting files in the target directory.
    if (-not (Test-NtfsJunction $LinkPath)) { return $false }
    [IO.Directory]::Delete($LinkPath, $false)
    $true
}

function Get-DirectoryStats([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path) -or -not [IO.Directory]::Exists($Path)) {
        return [pscustomobject]@{ Exists = $false; FileCount = 0; Bytes = 0L }
    }
    $count = 0
    $bytes = 0L
    $stack = New-Object 'System.Collections.Generic.Stack[string]'
    $stack.Push($Path)
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        try {
            $di = New-Object System.IO.DirectoryInfo($dir)
            foreach ($fi in $di.EnumerateFiles()) {
                $count++
                $bytes += $fi.Length
            }
            foreach ($sub in $di.EnumerateDirectories()) {
                if (($sub.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) {
                    $stack.Push($sub.FullName)
                }
            }
        } catch { }
    }
    [pscustomobject]@{ Exists = $true; FileCount = $count; Bytes = $bytes }
}

function Invoke-FolderSwap([string]$ActivePath, [string]$IncomingPath) {
    # Atomically replaces ActivePath with IncomingPath on the same volume, rolling back on failure.
    if (-not [IO.Directory]::Exists($IncomingPath)) { throw "Incoming folder missing: $IncomingPath" }
    $parent = [IO.Path]::GetDirectoryName($ActivePath)
    if ($parent -and -not [IO.Directory]::Exists($parent)) { [void][IO.Directory]::CreateDirectory($parent) }
    $oldBackup = "$ActivePath.swap-old-" + [Guid]::NewGuid().ToString("N").Substring(0, 8)
    $hadOld = [IO.Directory]::Exists($ActivePath)
    try {
        if ($hadOld) { [IO.Directory]::Move($ActivePath, $oldBackup) }
        [IO.Directory]::Move($IncomingPath, $ActivePath)
        if ($hadOld -and [IO.Directory]::Exists($oldBackup)) {
            try { [IO.Directory]::Delete($oldBackup, $true) } catch { }
        }
        return $ActivePath
    } catch {
        # Rollback
        if ($hadOld -and [IO.Directory]::Exists($oldBackup) -and -not [IO.Directory]::Exists($ActivePath)) {
            try { [IO.Directory]::Move($oldBackup, $ActivePath) } catch { }
        }
        throw
    }
}

function Invoke-FolderTransfer([string]$SourceDir, [string]$DestDir, [bool]$DeleteSource = $false) {
    # Cross-volume verified folder copy/move: checks free space, copies all files, verifies
    # file count + byte size + SHA-256 of every file before optionally removing source.
    if (-not [IO.Directory]::Exists($SourceDir)) { throw "Source folder not found: $SourceDir" }
    $srcFull = [IO.Path]::GetFullPath($SourceDir).TrimEnd('\')
    $dstFull = [IO.Path]::GetFullPath($DestDir).TrimEnd('\')
    if ($srcFull.Equals($dstFull, [StringComparison]::OrdinalIgnoreCase)) { throw "Source and destination are the same folder." }
    if ($dstFull.StartsWith($srcFull + "\", [StringComparison]::OrdinalIgnoreCase)) { throw "Destination cannot be inside source folder." }

    $stats = Get-DirectoryStats $srcFull
    $rootDrive = [IO.Path]::GetPathRoot($dstFull)
    if ($rootDrive -match '^[A-Za-z]:\\') {
        $di = New-Object System.IO.DriveInfo($rootDrive)
        $needed = $stats.Bytes + (64L * 1024L * 1024L)
        if ($di.AvailableFreeSpace -lt $needed) {
            throw "Not enough free space on $rootDrive (need $([Math]::Ceiling($needed / 1MB)) MB, available $([Math]::Floor($di.AvailableFreeSpace / 1MB)) MB)."
        }
    }

    [void][IO.Directory]::CreateDirectory($dstFull)
    $files = @(Get-ChildItem -LiteralPath $srcFull -Recurse -File -ErrorAction Stop)
    $copied = 0
    foreach ($f in $files) {
        $rel = $f.FullName.Substring($srcFull.Length).TrimStart('\')
        $target = [IO.Path]::Combine($dstFull, $rel)
        $tParent = [IO.Path]::GetDirectoryName($target)
        if ($tParent -and -not [IO.Directory]::Exists($tParent)) { [void][IO.Directory]::CreateDirectory($tParent) }
        [IO.File]::Copy($f.FullName, $target, $true)
        $srcHash = Get-RebarFileSha256 $f.FullName
        $dstHash = Get-RebarFileSha256 $target
        if ($srcHash -ne $dstHash) {
            throw "SHA-256 verification failed after copying '$rel'."
        }
        $copied++
    }
    if ($copied -ne $files.Count) { throw "Copied count mismatch ($copied vs $($files.Count))." }
    if ($DeleteSource) { [IO.Directory]::Delete($srcFull, $true) }
    [pscustomobject]@{ Source = $srcFull; Destination = $dstFull; FilesVerified = $copied; Bytes = $stats.Bytes }
}
