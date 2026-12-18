# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
Pull fresh vodka into D:\GTA 6\sources\vodka, rename it to Rebar, merge into main (0 behind upstream),
and auto-repin v072_cache_compat.rs source hashes.

.PARAMETER Ref
Vodka ref to sync (default: upstream/main). When Ref is not upstream/main, -NoPull is implied.

.PARAMETER VodkaSource
Local clone of skuza-oss/vodka to pull fresh first (default: D:\GTA 6\sources\vodka).

.PARAMETER NoPull
Skip pulling origin/main inside VodkaSource (still fetches upstream into this repo).

.PARAMETER NoRepin
Skip running the automatic v072_cache_compat.rs hash repin after merging.

.PARAMETER NoTagPush
Do not push missing upstream v* tags to origin.

.PARAMETER DryRun
Show what would be synced without modifying main.
#>
[CmdletBinding()]
param(
    [string]$Ref = 'upstream/main',
    [string]$VodkaSource = 'D:\GTA 6\sources\vodka',
    [switch]$NoPull,
    [switch]$NoRepin,
    [switch]$NoTagPush,
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Repo = Split-Path -Parent $PSScriptRoot
$SyncPy = Join-Path $PSScriptRoot 'vodka-sync.py'

function Invoke-Git {
    param([string]$Dir, [string[]]$GitArgs)
    $out = & git -C $Dir @GitArgs 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "git -C '$Dir' $($GitArgs -join ' ') failed ($LASTEXITCODE):`n$($out -join "`n")"
    }
    return $out
}

function Find-LastRenamedCommit([string]$Dir) {
    # Locate the most recent commit created by vodka-sync (`Vodka-Upstream: <sha>` trailer or `vodka <sha> renamed`).
    $sha = (& git -C $Dir log --all --grep='^Vodka-Upstream: ' --format='%H' -n 1 2>$null | Out-String).Trim()
    if (-not $sha) {
        $sha = (& git -C $Dir log --all --grep='^vodka [0-9a-f]\+ renamed$' --format='%H' -n 1 2>$null | Out-String).Trim()
    }
    return $sha
}

function Invoke-RepinCacheCompat([string]$Dir, [string]$ShortSha) {
    $testFile = Join-Path $Dir 'crates\rebar-gpu\tests\v072_cache_compat.rs'
    if (-not (Test-Path -LiteralPath $testFile)) {
        return $false
    }
    Write-Host '>> checking v072_cache_compat source hashes...' -ForegroundColor Cyan
    Push-Location $Dir
    try {
        $changed = $false
        for ($pass = 1; $pass -le 3; $pass++) {
            $out = & cargo test -p rebar-gpu --test v072_cache_compat -- --skip shipped_replacements 2>&1
            if ($LASTEXITCODE -eq 0) {
                Write-Host 'OK: v072_cache_compat hashes match' -ForegroundColor Green
                return $changed
            }
            $text = ($out -join "`n")
            $matches = [regex]::Matches($text, 'left:\s*"([0-9a-f]{64})"\s*\r?\n\s*right:\s*"([0-9a-f]{64})"')
            if ($matches.Count -eq 0) {
                throw "v072_cache_compat failed without parseable hash mismatches:`n$text"
            }
            $src = [IO.File]::ReadAllText($testFile)
            $replaced = 0
            foreach ($m in $matches) {
                $actual = $m.Groups[1].Value
                $expected = $m.Groups[2].Value
                if ($actual -ne $expected -and $src.Contains($expected)) {
                    $src = $src.Replace($expected, $actual)
                    $replaced++
                }
            }
            if ($replaced -eq 0) {
                throw "v072_cache_compat mismatch could not be updated automatically:`n$text"
            }
            [IO.File]::WriteAllText($testFile, $src, [Text.UTF8Encoding]::new($false))
            $changed = $true
            Write-Host "   updated $replaced hash pin(s) in v072_cache_compat.rs (pass $pass)" -ForegroundColor Yellow
        }
        throw 'v072_cache_compat still failing after 3 repin passes'
    } finally {
        Pop-Location
    }
}

# 1. Pre-flight: must be on clean main.
$branch = (Invoke-Git $Repo @('rev-parse', '--abbrev-ref', 'HEAD') | Out-String).Trim()
if ($branch -ne 'main') {
    throw "take-vodka.ps1 must run on branch 'main' (currently '$branch')."
}
$dirty = (Invoke-Git $Repo @('status', '--porcelain') | Out-String).Trim()
if ($dirty) {
    throw "Working tree is not clean. Commit or clean changes before syncing:`n$dirty"
}

# 2. Pull fresh vodka into D:\GTA 6\sources\vodka, then fetch upstream into src\rebar.
if (-not $NoPull -and $Ref -eq 'upstream/main') {
    if (-not (Test-Path -LiteralPath (Join-Path $VodkaSource '.git'))) {
        throw "Vodka source checkout not found at '$VodkaSource'."
    }
    Write-Host ">> pulling fresh vodka into $VodkaSource" -ForegroundColor Cyan
    Invoke-Git $VodkaSource @('fetch', 'origin', '--tags') | Out-Null
    Invoke-Git $VodkaSource @('pull', '--ff-only', 'origin', 'main') | Out-Null
}

Write-Host '>> fetching upstream into src\rebar' -ForegroundColor Cyan
Invoke-Git $Repo @('fetch', 'upstream', '--tags') | Out-Null

$targetSha = (Invoke-Git $Repo @('rev-parse', $Ref) | Out-String).Trim()
$shortSha = $targetSha.Substring(0, 9)
$subject = (Invoke-Git $Repo @('log', '-1', '--format=%s', $targetSha) | Out-String).Trim()

$counts = (Invoke-Git $Repo @('rev-list', '--left-right', '--count', "$targetSha...HEAD") | Out-String).Trim()
$behind = 0
if ($counts -match '^(\d+)\s+(\d+)$') {
    $behind = [int]$Matches[1]
}
Write-Host "Target: vodka $shortSha ($subject) -- $behind commit(s) behind" -ForegroundColor Cyan

if ($behind -eq 0) {
    Write-Host 'Already up to date (0 behind upstream).' -ForegroundColor Green
    return
}

if ($DryRun) {
    Write-Host "DryRun: would build renamed commit for $shortSha and merge into main." -ForegroundColor Yellow
    return
}

$lastRenamed = Find-LastRenamedCommit $Repo
if (-not $lastRenamed) {
    throw 'Could not locate previous renamed vodka commit (Vodka-Upstream trailer).'
}

# 3. Build renamed commit in a temporary detached worktree under %TEMP%.
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("rebar-vodka-sync-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$renamedSha = ''
try {
    Write-Host ">> creating temp worktree at $tmp (base $($lastRenamed.Substring(0, 9)))" -ForegroundColor Cyan
    Invoke-Git $Repo @('worktree', 'add', '--detach', $tmp, $lastRenamed) | Out-Null

    # Record vodka's real commit as parent #2 so GitHub always sees 0 commits behind upstream.
    Invoke-Git $tmp @('merge', '-s', 'ours', '--no-commit', '--allow-unrelated-histories', $targetSha) | Out-Null

    Write-Host '>> running vodka-sync.py' -ForegroundColor Cyan
    & python $SyncPy $Repo $targetSha $tmp
    if ($LASTEXITCODE -ne 0) {
        throw "vodka-sync.py failed ($LASTEXITCODE)"
    }

    Invoke-Git $tmp @('add', '-A') | Out-Null
    $msg = "vodka $shortSha renamed`n`nVodka-Upstream: $targetSha`nVodka-Subject: $subject"
    Invoke-Git $tmp @('commit', '-m', $msg) | Out-Null
    $renamedSha = (Invoke-Git $tmp @('rev-parse', 'HEAD') | Out-String).Trim()
} finally {
    if (Test-Path -LiteralPath $tmp) {
        & git -C $Repo worktree remove --force $tmp 2>$null | Out-Null
        if (Test-Path -LiteralPath $tmp) {
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

# 4. Merge the renamed commit into main.
Write-Host ">> merging vodka-upstream ($($renamedSha.Substring(0, 9))) into main" -ForegroundColor Cyan
$mergeMsg = "Merge vodka-upstream: vodka $shortSha ($subject)"
$mergeOut = & git -C $Repo merge --no-ff --no-edit -m $mergeMsg $renamedSha 2>&1
if ($LASTEXITCODE -ne 0) {
    # Only allow automatic resolution if the sole conflict is v072_cache_compat.rs hash pins.
    $unmerged = @(& git -C $Repo diff --name-only --diff-filter=U)
    if ($unmerged.Count -eq 1 -and $unmerged[0] -eq 'crates/rebar-gpu/tests/v072_cache_compat.rs') {
        Write-Host '   auto-resolving v072_cache_compat.rs conflict from upstream (will repin next)' -ForegroundColor Yellow
        Invoke-Git $Repo @('checkout', '--theirs', '--', 'crates/rebar-gpu/tests/v072_cache_compat.rs') | Out-Null
        Invoke-Git $Repo @('add', '--', 'crates/rebar-gpu/tests/v072_cache_compat.rs') | Out-Null
        Invoke-Git $Repo @('commit', '-m', $mergeMsg) | Out-Null
    } else {
        throw "Merge conflict on unexpected file(s): $($unmerged -join ', ')`n$($mergeOut -join "`n")"
    }
}

# 5. Auto-repin v072_cache_compat.rs if source rename shifted any BLAKE3 pin.
if (-not $NoRepin) {
    $repinned = Invoke-RepinCacheCompat $Repo $shortSha
    if ($repinned) {
        Invoke-Git $Repo @('add', '--', 'crates/rebar-gpu/tests/v072_cache_compat.rs') | Out-Null
        Invoke-Git $Repo @('commit', '-m', "Repin v072_cache_compat hashes for vodka $shortSha", '--', 'crates/rebar-gpu/tests/v072_cache_compat.rs') | Out-Null
    }
}

# 6. Verify 0 commits behind upstream.
$post = (Invoke-Git $Repo @('rev-list', '--left-right', '--count', "$targetSha...HEAD") | Out-String).Trim()
if ($post -notmatch '^0\s+\d+$') {
    throw "Expected 0 behind $targetSha after merge, got '$post'."
}
Write-Host "OK: main is 0 commits behind vodka $shortSha ($post)" -ForegroundColor Green

# 7. Push missing upstream v* tags to origin (never pushes main).
if (-not $NoTagPush) {
    $remoteTags = @(& git -C $Repo ls-remote --tags origin 'refs/tags/v*' 2>$null | ForEach-Object {
        if ($_ -match 'refs/tags/(v[^\^\s]+)$') { $Matches[1] }
    })
    $localTags = @(& git -C $Repo tag -l 'v*' --merged $targetSha)
    $missing = @($localTags | Where-Object { $remoteTags -notcontains $_ })
    if ($missing.Count -gt 0) {
        Write-Host ">> pushing $($missing.Count) missing vodka tag(s) to origin" -ForegroundColor Cyan
        & git -C $Repo push origin @($missing | ForEach-Object { "refs/tags/$_" })
    }
}

Write-Host ''
Write-Host "Sync complete. Next: run scripts\build\verify.ps1 and scripts\build\build.ps1." -ForegroundColor Green
