# lib/GameCheck.ps1: the game file check. Hashes the key game files (the exe,
# MicrosoftGame.config and every *.dll in the game folder root) against data/known-good.json,
# in a background runspace with per-file progress, and keeps gamecheck-cache.json in the work
# folder so unchanged files are not hashed again and a launch knows when a re-check is due.
# Functions only. Read-only on the game folder.

function Get-KnownGoodPath([string]$AppRoot) { [IO.Path]::Combine($AppRoot, "data", "known-good.json") }

function Get-GameCheckCachePath($Folders) { [IO.Path]::Combine($Folders.Root, "gamecheck-cache.json") }

function Get-GameCheckResults { @("OK", "DIFFERENT", "MISSING", "EXTRA") }

# ---------------------------------------------------------------- reference

function Read-KnownGood([string]$Path) {
    # The reference list as Title, TitleId, Version, Fingerprint and Files (Path, Size, Sha256 in
    # lower case). Throws when the file is missing or malformed. Every path must be a plain file
    # name: the key files all sit in the game folder root, and a name with \ / : or ".." could
    # point the check outside it.
    $json = Read-JsonFile $Path
    $names = @($json.PSObject.Properties | ForEach-Object { $_.Name })
    if ($names -notcontains "files" -or $names -notcontains "version") { throw "$Path has no files or version" }
    $files = New-Object System.Collections.Generic.List[object]
    foreach ($f in @($json.files)) {
        $fields = @($f.PSObject.Properties | ForEach-Object { $_.Name })
        foreach ($need in "path", "size", "sha256") { if ($fields -notcontains $need) { throw "$Path has a file entry without $need" } }
        $name = [string]$f.path
        if ($name -notmatch '^[^\\/:*?"<>|]+$' -or $name.Trim('.') -eq "") { throw "$Path has a path that is not a plain file name: '$name'" }
        if ([string]$f.sha256 -notmatch '^[0-9A-Fa-f]{64}$') { throw "$Path has a bad sha256 for $name" }
        $size = [long]$f.size
        if ($size -lt 0) { throw "$Path has a negative size for $name" }
        $files.Add([pscustomobject]@{ Path = $name; Size = $size; Sha256 = ([string]$f.sha256).ToLowerInvariant() })
    }
    if ($files.Count -eq 0) { throw "$Path lists no files" }
    $title = ""; $titleId = ""
    if ($names -contains "title") { $title = [string]$json.title }
    if ($names -contains "titleId") { $titleId = [string]$json.titleId }
    # Fingerprint: changes whenever the reference list does, so a pass recorded against an older
    # list does not count for a newer one.
    $lines = ($files | ForEach-Object { "{0}|{1}|{2}" -f $_.Path.ToLowerInvariant(), $_.Size, $_.Sha256 }) -join "`n"
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $fingerprint = -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes("$($json.version)`n$lines")) | ForEach-Object { $_.ToString("x2") }) }
    finally { $sha.Dispose() }
    [pscustomobject]@{ Title = $title; TitleId = $titleId; Version = [string]$json.version; Fingerprint = $fingerprint; Files = $files.ToArray() }
}

# ---------------------------------------------------------------- key files

function Get-GameKeyFiles([string]$GameDir) {
    # The key files present in $GameDir, as FileInfo objects: game_scarlett_master.exe,
    # MicrosoftGame.config (whatever its case on disk) and every *.dll in the root, by name.
    # A missing folder gives none.
    if ($GameDir -eq "" -or -not [IO.Directory]::Exists($GameDir)) { return @() }
    $keys = New-Object System.Collections.Generic.List[object]
    foreach ($path in [IO.Directory]::GetFiles($GameDir)) {
        $name = [IO.Path]::GetFileName($path)
        # GetFiles("*.dll") would also match "x.dllold" (8.3 name quirk), so filter by hand.
        if ($name -ieq "game_scarlett_master.exe" -or $name -ieq "MicrosoftGame.config" -or $name.EndsWith(".dll", [StringComparison]::OrdinalIgnoreCase)) {
            $keys.Add((New-Object System.IO.FileInfo $path))
        }
    }
    @($keys | Sort-Object { $_.Name.ToLowerInvariant() })
}

function Get-GameFileStamp($Info) {
    # "size|last write ticks (UTC)": the part of Get-FileSha256's cache key after the path.
    "{0}|{1}" -f $Info.Length, $Info.LastWriteTimeUtc.Ticks
}

function Get-GameFileStamps([string]$GameDir) {
    # Lower-case file name -> stamp for every key file present.
    $stamps = @{}
    foreach ($info in @(Get-GameKeyFiles $GameDir)) { $stamps[$info.Name.ToLowerInvariant()] = Get-GameFileStamp $info }
    $stamps
}

# ---------------------------------------------------------------- the check

function Test-GameFiles($Reference, [string]$GameDir, $HashCache = $null, $Progress = $null) {
    # Hashes every key file and sets it against $Reference (Read-KnownGood). Each row has Path,
    # Size, ExpectedSize, Sha256 (full, lower case), Short, ExpectedSha256, Result and Detail.
    # Result is OK, DIFFERENT (size or hash, or unreadable), MISSING or EXTRA (a key file the
    # reference does not list: a warning). Passed is true when nothing is DIFFERENT or MISSING.
    # $HashCache: as for Get-FileSha256. $Progress (a synchronized hashtable) gets Total, Done,
    # Current and Rows (in check order) as it goes, for a UI to poll. Stamps and HashKeys are for
    # Save-GameCheckCache (HashKeys in Get-FileSha256's key form).
    $present = @{}
    foreach ($info in @(Get-GameKeyFiles $GameDir)) { $present[$info.Name.ToLowerInvariant()] = $info }
    $listed = @{}
    $work = New-Object System.Collections.Generic.List[object]
    foreach ($ref in $Reference.Files) {
        $listed[$ref.Path.ToLowerInvariant()] = $true
        $work.Add([pscustomobject]@{ Path = $ref.Path; Ref = $ref })
    }
    foreach ($name in @($present.Keys | Sort-Object)) {
        if (-not $listed.ContainsKey($name)) { $work.Add([pscustomobject]@{ Path = $present[$name].Name; Ref = $null }) }
    }
    if ($null -ne $Progress) { $Progress.Total = $work.Count; $Progress.Done = 0; $Progress.Rows = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList)) }

    $rows = New-Object System.Collections.Generic.List[object]
    $stamps = @{}
    $hashKeys = @{}
    foreach ($item in $work) {
        if ($null -ne $Progress) { $Progress.Current = $item.Path }
        $row = [pscustomobject]@{ Path = $item.Path; Size = $null; ExpectedSize = $null; Sha256 = ""; Short = ""; ExpectedSha256 = ""; Result = ""; Detail = "" }
        if ($null -ne $item.Ref) { $row.ExpectedSize = $item.Ref.Size; $row.ExpectedSha256 = $item.Ref.Sha256 }
        $info = $present[$item.Path.ToLowerInvariant()]
        if ($null -eq $info) {
            $row.Result = "MISSING"; $row.Detail = "not in the game folder"
        } else {
            $row.Size = $info.Length
            $stamps[$info.Name.ToLowerInvariant()] = Get-GameFileStamp $info
            $hashKeys[$info.Name.ToLowerInvariant()] = "{0}|{1}" -f $info.FullName.ToLowerInvariant(), (Get-GameFileStamp $info)
            $readError = ""
            try { $row.Sha256 = Get-FileSha256 $info.FullName $HashCache } catch { $readError = $_.Exception.Message }
            if ($row.Sha256 -ne "") { $row.Short = $row.Sha256.Substring(0, 12) }
            if ($readError -ne "") { $row.Result = "DIFFERENT"; $row.Detail = "could not read: $readError" }
            elseif ($null -eq $item.Ref) { $row.Result = "EXTRA"; $row.Detail = "not in the reference list" }
            elseif ($row.Size -ne $row.ExpectedSize) { $row.Result = "DIFFERENT"; $row.Detail = "size $($row.Size), expected $($row.ExpectedSize)" }
            elseif ($row.Sha256 -ne $row.ExpectedSha256) { $row.Result = "DIFFERENT"; $row.Detail = "hash differs" }
            else { $row.Result = "OK" }
        }
        $rows.Add($row)
        if ($null -ne $Progress) { [void]$Progress.Rows.Add($row); $Progress.Done = $rows.Count }
    }
    if ($null -ne $Progress) { $Progress.Current = "" }

    $counts = [ordered]@{}
    foreach ($r in Get-GameCheckResults) { $counts[$r] = @($rows | Where-Object { $_.Result -eq $r }).Count }
    [pscustomobject]@{
        GameDir = $GameDir; Version = $Reference.Version; Fingerprint = $Reference.Fingerprint
        Rows = $rows.ToArray(); Counts = $counts; Passed = ($counts.DIFFERENT -eq 0 -and $counts.MISSING -eq 0)
        Stamps = $stamps; HashKeys = $hashKeys; Checked = (Get-Date)
    }
}

function Get-GameCheckSummary($Result) {
    # One line for the Game files page, the status bar and the logs bundle:
    # "Checked 18 files against 1.0.2.1: all OK" or "...: 1 different, 2 missing, 1 extra".
    $parts = @()
    foreach ($r in "DIFFERENT", "MISSING", "EXTRA") {
        if ($Result.Counts[$r] -gt 0) { $parts += "$($Result.Counts[$r]) $($r.ToLowerInvariant())" }
    }
    $verdict = "all OK"
    if ($parts.Count -gt 0) { $verdict = $parts -join ", " }
    "Checked {0} files against {1}: {2}" -f @($Result.Rows).Count, $Result.Version, $verdict
}

# ---------------------------------------------------------------- background job

function Start-GameCheckJob($Reference, [string]$GameDir, $HashCache) {
    # Runs Test-GameFiles in a background runspace. Poll the returned job's Progress (Total, Done,
    # Current, Rows; then Result, or Error) and Handle.IsCompleted; Stop-GameCheckJob after.
    # $HashCache must be a synchronized hashtable (Read-GameCheckCache gives one).
    $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    foreach ($name in "Get-FileSha256", "Get-GameKeyFiles", "Get-GameFileStamp", "Get-GameCheckResults", "Test-GameFiles") {
        $iss.Commands.Add((New-Object System.Management.Automation.Runspaces.SessionStateFunctionEntry $name, (Get-Item "function:$name").ScriptBlock.ToString()))
    }
    $runspace = [runspacefactory]::CreateRunspace($iss)
    $runspace.Open()
    $progress = [hashtable]::Synchronized(@{ Total = @($Reference.Files).Count; Done = 0; Current = ""; Rows = @(); Result = $null; Error = "" })
    $ps = [powershell]::Create()
    $ps.Runspace = $runspace
    [void]$ps.AddScript({
            param($Reference, [string]$GameDir, $HashCache, $Progress)
            try { $Progress.Result = Test-GameFiles $Reference $GameDir $HashCache $Progress }
            catch { $Progress.Error = $_.Exception.Message }
        }).AddArgument($Reference).AddArgument($GameDir).AddArgument($HashCache).AddArgument($progress)
    [pscustomobject]@{ Shell = $ps; Runspace = $runspace; Handle = $ps.BeginInvoke(); Progress = $progress }
}

function Stop-GameCheckJob {
    # Waits up to $TimeoutMs for the job (0: stop it now if it is not done), frees it and returns
    # the finished result, or $null when it was stopped or failed (Progress.Error says why).
    param($Job, [int]$TimeoutMs = 0)
    try {
        if ($Job.Handle.AsyncWaitHandle.WaitOne($TimeoutMs)) { [void]$Job.Shell.EndInvoke($Job.Handle) }
        else { $Job.Shell.Stop(); if ($Job.Progress.Error -eq "") { $Job.Progress.Error = "stopped" }; $Job.Progress.Result = $null }
    } finally {
        $Job.Shell.Dispose(); $Job.Runspace.Dispose()
    }
    $Job.Progress.Result
}

# ---------------------------------------------------------------- cache

function Read-GameCheckCache([string]$Path) {
    # Hashes (a synchronized hashtable in Get-FileSha256's key form, for Start-GameCheckJob) and
    # LastPass (GameDir, Fingerprint, Stamps of the last passing check, or $null). A missing or
    # broken cache file is the same as an empty one; it only costs a re-hash.
    $cache = @{ Hashes = [hashtable]::Synchronized(@{}); LastPass = $null }
    if (-not [IO.File]::Exists($Path)) { return $cache }
    try { $json = Read-JsonFile $Path } catch { return $cache }
    if ($json -isnot [pscustomobject]) { return $cache }   # null, a list or a bare value
    $names = @($json.PSObject.Properties | ForEach-Object { $_.Name })
    if ($names -contains "hashes" -and $null -ne $json.hashes) {
        foreach ($p in $json.hashes.PSObject.Properties) {
            if ([string]$p.Value -match '^[0-9a-f]{64}$') { $cache.Hashes[$p.Name] = [string]$p.Value }
        }
    }
    if ($names -contains "lastPass" -and $null -ne $json.lastPass) {
        $last = $json.lastPass
        $fields = @($last.PSObject.Properties | ForEach-Object { $_.Name })
        if ($fields -contains "gameDir" -and $fields -contains "fingerprint" -and $fields -contains "stamps" -and $null -ne $last.stamps) {
            $stamps = @{}
            foreach ($p in $last.stamps.PSObject.Properties) { $stamps[$p.Name] = [string]$p.Value }
            $cache.LastPass = [pscustomobject]@{ GameDir = [string]$last.gameDir; Fingerprint = [string]$last.fingerprint; Stamps = $stamps }
        }
    }
    $cache
}

function Save-GameCheckCache($Cache, $Result, [string]$Path) {
    # Records $Result in $Cache and writes it to $Path. Only the hashes of the files just checked
    # are written, so the file never grows past one game folder. A pass becomes LastPass; a
    # failing check leaves the last pass alone, so putting the files back needs no re-check.
    $hashes = [ordered]@{}
    foreach ($row in $Result.Rows) {
        $name = $row.Path.ToLowerInvariant()
        if ($row.Sha256 -ne "" -and $Result.HashKeys.ContainsKey($name)) { $hashes[$Result.HashKeys[$name]] = $row.Sha256 }
    }
    if ($Result.Passed) {
        $Cache.LastPass = [pscustomobject]@{ GameDir = $Result.GameDir; Fingerprint = $Result.Fingerprint; Stamps = $Result.Stamps }
    }
    $last = $null
    if ($null -ne $Cache.LastPass) {
        $sorted = [ordered]@{}
        foreach ($k in @($Cache.LastPass.Stamps.Keys | Sort-Object)) { $sorted[$k] = $Cache.LastPass.Stamps[$k] }
        $last = [ordered]@{ gameDir = $Cache.LastPass.GameDir; fingerprint = $Cache.LastPass.Fingerprint; stamps = $sorted }
    }
    Write-JsonFile ([ordered]@{ hashes = $hashes; lastPass = $last }) $Path
}

function Test-GameCheckNeeded($Cache, $Reference, [string]$GameDir) {
    # True when the check should run again before a launch: no passing check yet, or it was for
    # another game folder or reference list, or any key file was added, removed, or changed size
    # or modification time since. Reads file stamps only; hashes nothing.
    $last = $Cache.LastPass
    if ($null -eq $last) { return $true }
    if (-not [string]::Equals($last.GameDir, $GameDir, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    if ($last.Fingerprint -ne $Reference.Fingerprint) { return $true }
    $now = Get-GameFileStamps $GameDir
    if ($now.Count -ne $last.Stamps.Count) { return $true }
    foreach ($name in $now.Keys) {
        if (-not $last.Stamps.ContainsKey($name) -or $last.Stamps[$name] -ne $now[$name]) { return $true }
    }
    $false
}
