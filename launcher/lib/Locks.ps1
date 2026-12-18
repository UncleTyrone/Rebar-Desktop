# lib/Locks.ps1: machine locks. Rebar refuses Launch and Preload while another job on this PC
# holds a lock file (the team's PR tester, for one), and holds its own <Root>\rebar.lock while a
# run or a preload is active, so a second Rebar window refuses too. Reading a lock is cheap: the
# file's existence and its first line. Functions only.

function Format-LockHolder([string]$Line) {
    # The holder text shown to the user: control and format characters (zero-width, bidi marks)
    # removed, trimmed, at most 120 characters.
    $clean = ([regex]::Replace([string]$Line, '[\p{Cc}\p{Cf}]', '')).Trim()
    if ($clean -eq "") { return "unknown (its first line is empty)" }
    if ($clean.Length -gt 120) { $clean = $clean.Substring(0, 117) + "..." }
    $clean
}

function Read-LockLine([string]$Path) {
    # The first line of a lock file (at most 1024 characters, "" when empty), or $null when there is
    # no such file. Opened shared, so the holder may write or delete it meanwhile. A lock that exists
    # but cannot be read still counts as held.
    if (-not [IO.File]::Exists($Path)) { return $null }
    $share = [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
    try { $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, $share) }
    catch [System.IO.FileNotFoundException] { return $null }
    catch [System.IO.DirectoryNotFoundException] { return $null }
    catch [System.IO.IOException] { return "(could not read it: $($_.Exception.Message))" }
    catch [System.UnauthorizedAccessException] { return "(could not read it: access denied)" }
    try {
        $reader = New-Object System.IO.StreamReader $fs, ([Text.Encoding]::UTF8), $true
        $buf = New-Object char[] 1024
        $n = $reader.Read($buf, 0, $buf.Length)
        [string]::new($buf, 0, $n) -split "`r?`n", 2 | Select-Object -First 1
    } finally { $fs.Dispose() }
}

function New-OwnLockLine([string]$Kind, [int]$ProcessId = $PID, [datetime]$Now = (Get-Date)) {
    # "rebar <pid> <run|preload> <local time>": the first line of rebar.lock.
    "rebar $ProcessId $Kind $($Now.ToString('yyyy-MM-ddTHH:mm:ss', [Globalization.CultureInfo]::InvariantCulture))"
}

function Test-OwnLockStale([string]$Line) {
    # A rebar.lock is stale when its line does not parse, its process is gone, or that pid now
    # belongs to a process started after the lock was written (Windows reuses pids).
    if ($Line -notmatch '^rebar (\d+) (run|preload) (\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})$') { return $true }
    # It matched but may still not convert (a pid past Int32, 02-30, hour 25): that too does not parse.
    $holderPid = 0
    $at = [datetime]::MinValue
    if (-not [int]::TryParse($Matches[1], [ref]$holderPid)) { return $true }
    if (-not [datetime]::TryParseExact($Matches[3], "yyyy-MM-ddTHH:mm:ss", [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$at)) { return $true }
    $p = Get-Process -Id $holderPid -ErrorAction SilentlyContinue
    if ($null -eq $p) { return $true }
    try { return $p.StartTime -gt $at.AddSeconds(2) }
    catch [System.ComponentModel.Win32Exception] { return $false }   # another user's process: alive, start unknown
    catch [System.InvalidOperationException] { return $true }        # it exited just now
    finally { $p.Dispose() }
}

function Get-HeldLocks([string]$OwnLock, [string[]]$LockFiles) {
    # Every lock held now, as Path, Holder (the sanitized first line), Mine and Kind; empty when the
    # PC is free. $OwnLock (rebar.lock) comes first and counts only when it is not stale; Mine is
    # true when this process holds it (its pid is ours), and Kind is then its run or preload. One
    # exists check per file and the first line of each that exists, so it is cheap enough for the UI
    # timer.
    $held = New-Object System.Collections.Generic.List[object]
    $seen = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::OrdinalIgnoreCase)
    foreach ($path in @(@($OwnLock) + @($LockFiles))) {
        if ([string]$path -eq "" -or -not $seen.Add([string]$path)) { continue }
        $line = Read-LockLine $path
        if ($null -eq $line) { continue }
        $mine = $false; $kind = ""
        if ($path -eq $OwnLock) {
            if (Test-OwnLockStale $line) { continue }
            # Not stale, so the line parses and its pid is a live process: ours when it is this one.
            if ($line -match '^rebar (\d+) (run|preload) ' -and [int]$Matches[1] -eq $PID) { $mine = $true; $kind = $Matches[2] }
        }
        $held.Add([pscustomobject]@{ Path = [string]$path; Holder = (Format-LockHolder $line); Mine = $mine; Kind = $kind })
    }
    $held.ToArray()
}

function Get-LockProblems($Held, [string]$Action = "launch") {
    # One sentence per held lock, for the launch or preload refusal.
    @(@($Held) | ForEach-Object {
        if ($_.Mine) {
            $what = if ($_.Kind -eq "preload") { "a preload" } else { "the game" }
            "This window is already running $what ($($_.Path)). Wait for it to end, then $Action again."
        }
        else { "The PC is busy: $($_.Path) is held by '$($_.Holder)'. Wait for that job to end, then $Action again." }
    })
}

function Enter-OwnLock([string]$Path, [string]$Kind) {
    # Takes rebar.lock for a run or a preload and returns the line written; throws when a live
    # holder has it. The line goes into a temp file that is then moved into place: the lock never
    # exists half-written, and the move fails when the lock exists. A stale lock is deleted first,
    # only while it still reads the same.
    if ($Kind -notin "run", "preload") { throw "Unknown lock kind '$Kind' (run or preload)." }
    $line = New-OwnLockLine $Kind
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    $tmp = "$Path.tmp-$PID-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    [IO.File]::WriteAllText($tmp, "$line`r`n", (New-Object System.Text.UTF8Encoding $false))
    try {
        foreach ($attempt in 1, 2, 3) {
            try { [IO.File]::Move($tmp, $Path); return $line }
            catch [System.IO.IOException] {
                $current = Read-LockLine $Path
                if ($null -eq $current) { continue }   # removed meanwhile: try again
                if (-not (Test-OwnLockStale $current)) { throw "Rebar is already busy on this PC: $Path is held by '$(Format-LockHolder $current)'." }
                if ((Read-LockLine $Path) -ceq $current) { [IO.File]::Delete($Path) }
            }
        }
        throw "Could not take $($Path): it kept coming back."
    } finally {
        if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) }
    }
}

function Exit-OwnLock([string]$Path, [string]$Line) {
    # Removes rebar.lock only while its first line is still $Line (ours). True when removed.
    if ([string]$Line -eq "" -or [string]$Path -eq "") { return $false }
    $current = Read-LockLine $Path
    if ($null -eq $current -or $current -cne $Line) { return $false }
    try { [IO.File]::Delete($Path); $true } catch [System.IO.IOException] { $false }
}
