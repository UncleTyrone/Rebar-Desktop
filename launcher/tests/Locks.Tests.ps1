# tests/Locks.Tests.ps1: machine locks: holder text, reading a lock's first line, held, free,
# stale and our own rebar.lock. Temp lock files only; never reads or writes a real lock.

$dir = New-TempDir "locks [l]"
$own = [IO.Path]::Combine($dir, "work\rebar.lock")
$pr = [IO.Path]::Combine($dir, "prtest\lock")
[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($pr))

function Start-LiveProcess {
    # A hidden process that lives for about a minute: "another Rebar window" for the lock tests.
    Start-Process -FilePath $env:ComSpec -ArgumentList "/c ping -n 60 127.0.0.1 >nul" -WindowStyle Hidden -PassThru
}

function Get-DeadPid {
    # The pid of a process that has just exited (a reused one is very unlikely within the test).
    $p = Start-Process -FilePath $env:ComSpec -ArgumentList "/c exit 0" -WindowStyle Hidden -PassThru
    [void]$p.WaitForExit(10000)
    $id = $p.Id
    $p.Dispose()
    $id
}

# ---------------------------------------------------------------- holder text

Assert-Equal "pr-tester run 42" (Format-LockHolder "  pr-tester run 42  ") "the holder is trimmed"
Assert-Equal "abc" (Format-LockHolder "a`tb$([char]0)c$([char]27)") "control characters are removed"
Assert-Equal "evil.exe" (Format-LockHolder "$([char]0x202E)evil$([char]0x200B).exe") "bidi and zero-width marks are removed"
$long = Format-LockHolder ("x" * 300)
Assert-True ($long.Length -eq 120 -and $long.EndsWith("...")) "the holder is cut to 120 characters"
Assert-Equal 120 (Format-LockHolder ("y" * 120)).Length "120 characters are kept as they are"
Assert-True ((Format-LockHolder "  `t ") -like "unknown*") "an empty first line says the holder is unknown"

# ---------------------------------------------------------------- reading the first line

Assert-True ($null -eq (Read-LockLine $pr)) "no lock file reads as null (free)"
[IO.File]::WriteAllText($pr, "")
Assert-Equal "" (Read-LockLine $pr) "an empty lock file reads as an empty line (held)"
[IO.File]::WriteAllText($pr, "pr-tester 1234 PR #57`r`nsecond line`r`n", (New-Object System.Text.UTF8Encoding $true))
Assert-Equal "pr-tester 1234 PR #57" (Read-LockLine $pr) "only the first line is read, without the BOM"
[IO.File]::WriteAllText($pr, ("z" * 5000))
Assert-Equal 1024 (Read-LockLine $pr).Length "at most 1024 characters are read"
$block = [IO.File]::Open($pr, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
try { $locked = Read-LockLine $pr } finally { $block.Dispose() }
Assert-True ($null -ne $locked -and $locked -like "(could not read it*") "a lock that cannot be opened still counts as held"

# ---------------------------------------------------------------- held and free

[IO.File]::Delete($pr)
Assert-Equal 0 @(Get-HeldLocks $own @($pr)).Count "no lock files: the PC is free"
Assert-Equal 0 @(Get-HeldLocks $own @()).Count "an empty lock list: free"
[IO.File]::WriteAllText($pr, "pr-tester 1234 PR #57`r`n")
$held = @(Get-HeldLocks $own @($pr, $pr.ToUpperInvariant(), ""))
Assert-Equal 1 $held.Count "a lock file listed twice (any case) counts once; an empty entry is skipped"
Assert-True ($held[0].Path -eq $pr -and $held[0].Holder -eq "pr-tester 1234 PR #57") "a held lock gives its path and holder"
$problems = @(Get-LockProblems $held "launch")
Assert-True ($problems.Count -eq 1 -and $problems[0].Contains($pr) -and $problems[0].Contains("pr-tester 1234 PR #57") -and $problems[0].EndsWith("then launch again.")) "the refusal names the lock and its holder ($($problems -join ' | '))"
Assert-True (@(Get-LockProblems $held "preload")[0].EndsWith("then preload again.")) "and the action"
Assert-Equal 0 @(Get-LockProblems @() "launch").Count "no held lock, no problem"
# A foreign lock is never judged stale, even one that looks like ours with a dead pid.
[IO.File]::WriteAllText($pr, "rebar $(Get-DeadPid) run 2026-01-01T00:00:00")
Assert-Equal 1 @(Get-HeldLocks $own @($pr)).Count "a foreign lock file counts while it exists, whatever it says"
[IO.File]::Delete($pr)

# ---------------------------------------------------------------- our own rebar.lock

$line = Enter-OwnLock $own "run"
Assert-True ($line -match "^rebar $PID run \d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}$") "Enter-OwnLock writes 'rebar <pid> run <time>' ($line)"
Assert-Equal $line (Read-LockLine $own) "and it is the lock's first line"
Assert-Equal 0 @([IO.Directory]::GetFiles([IO.Path]::GetDirectoryName($own), "*.tmp-*")).Count "no temp file is left beside it"
$mine = @(Get-HeldLocks $own @($pr))
Assert-True ($mine.Count -eq 1 -and $mine[0].Path -eq $own -and $mine[0].Holder -eq $line) "a live rebar.lock is held (another window sees it)"
Assert-True ($mine[0].Mine -eq $true -and $mine[0].Kind -eq "run") "and it is marked as this process's own run"
$ownProblem = @(Get-LockProblems $mine "launch")[0]
Assert-True ($ownProblem.StartsWith("This window is already running the game") -and -not $ownProblem.Contains("busy")) "the refusal for our own lock does not call it another job ($ownProblem)"
[IO.File]::WriteAllText($pr, "pr-tester 1234 PR #57")
$both = @(Get-HeldLocks $own @($pr))
Assert-True ($both.Count -eq 2 -and $both[1].Mine -eq $false -and $both[1].Kind -eq "") "a foreign lock is never marked as ours"
[IO.File]::Delete($pr)
Assert-Throws { Enter-OwnLock $own "preload" } "a second window cannot take a live lock"
Assert-Equal $line (Read-LockLine $own) "and the lock is left as it was"
Assert-False (Exit-OwnLock $own "rebar 1 run 2026-01-01T00:00:00") "a lock that is not ours is not removed"
Assert-True ([IO.File]::Exists($own)) "it is still there"
Assert-True (Exit-OwnLock $own $line) "our own lock is removed"
Assert-False ([IO.File]::Exists($own)) "and is gone"
Assert-False (Exit-OwnLock $own $line) "removing it again does nothing"
Assert-False (Exit-OwnLock $own "") "an empty line removes nothing"
Assert-Throws { Enter-OwnLock $own "compile" } "only run and preload take the lock"

# Stale: a dead pid, a pid reused by a process started after the lock, a broken line.
$dead = "rebar $(Get-DeadPid) preload 2026-01-01T00:00:00"
$reused = "rebar $PID run 1999-01-01T00:00:00"
foreach ($case in @(@($dead, "a dead pid"), @($reused, "a reused pid"), @("half a line", "a broken line"))) {
    Assert-True (Test-OwnLockStale $case[0]) "$($case[1]) makes rebar.lock stale"
    [IO.File]::WriteAllText($own, $case[0])
    Assert-Equal 0 @(Get-HeldLocks $own @()).Count "a stale rebar.lock ($($case[1])) is ignored"
}
Assert-False (Test-OwnLockStale (New-OwnLockLine "run")) "a lock of this live process, written now, is not stale"
# A line that fits the pattern but does not convert (a pid past Int32, a date that does not exist)
# is stale too, not an error: a hand-edited or damaged lock must not keep Rebar from starting.
foreach ($case in @(@("rebar 99999999999 run 2026-11-28T10:00:00", "a pid too big for an int"), @("rebar 1234 run 2026-02-30T10:00:00", "a date that does not exist"), @("rebar 1234 preload 2026-11-28T25:00:00", "an hour past 23"))) {
    $stale = $null
    try { $stale = Test-OwnLockStale $case[0] } catch { $stale = "threw: $($_.Exception.Message)" }
    Assert-True ($stale -eq $true) "$($case[1]) makes rebar.lock stale ($stale)"
    [IO.File]::WriteAllText($own, $case[0])
    $heldNow = $null
    try { $heldNow = @(Get-HeldLocks $own @()).Count } catch { $heldNow = "threw: $($_.Exception.Message)" }
    Assert-Equal 0 $heldNow "and Get-HeldLocks ignores it ($($case[1]))"
}
[IO.File]::Delete($own)
# A live rebar.lock of another process (another Rebar window) is held, and not ours.
$other = Start-LiveProcess
try {
    [IO.File]::WriteAllText($own, (New-OwnLockLine "preload" -ProcessId $other.Id))
    $theirs = @(Get-HeldLocks $own @())
    Assert-True ($theirs.Count -eq 1 -and $theirs[0].Mine -eq $false) "another live process's rebar.lock is held and not marked as ours"
    Assert-True (@(Get-LockProblems $theirs "launch")[0].StartsWith("The PC is busy")) "and its refusal says the PC is busy"
} finally {
    if (-not $other.HasExited) { $other.Kill() }
    $other.Dispose()
    [IO.File]::Delete($own)
}
[IO.File]::WriteAllText($own, $dead)
$taken = Enter-OwnLock $own "preload"
Assert-True ($taken -match "^rebar $PID preload " -and (Read-LockLine $own) -eq $taken) "a stale lock is replaced by ours"
Assert-True (Exit-OwnLock $own $taken) "and ours is removed at the end"
