# SPDX-License-Identifier: GPL-3.0-or-later
<#
.SYNOPSIS
Pull fresh vodka into D:\GTA 6\sources\vodka, rename it to Rebar, merge into main (0 behind upstream),
and auto-repin v072_cache_compat.rs source hashes.

.PARAMETER Ref
Vodka ref to sync (default: upstream/main). When Ref is not upstream/main, -NoPull is implied.

.PARAMETER VodkaSource
Local clone of the vodka mirror (https://git.gtahub.st/github/skuza-oss--vodka) to pull fresh first (default: D:\GTA 6\sources\vodka).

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
    # Windows PowerShell 5.1 turns native stderr into ErrorRecords; git fetch/pull write
    # progress there even when the command succeeds, so do not treat that as terminating.
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & git -C $Dir @GitArgs 2>&1
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prev
    }
    if ($code -ne 0) {
        throw "git -C '$Dir' $($GitArgs -join ' ') failed ($code):`n$($out -join "`n")"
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
        for ($pass = 1; $pass -le 8; $pass++) {
            $prev = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                $out = & cargo test -p rebar-gpu --test v072_cache_compat --locked -- --skip shipped_replacements 2>&1
                $testCode = $LASTEXITCODE
            } finally {
                $ErrorActionPreference = $prev
            }
            if ($testCode -eq 0) {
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
        throw 'v072_cache_compat still failing after 8 repin passes'
    } finally {
        Pop-Location
    }
}

function Invoke-RepinRenamePins([string]$Dir) {
    # Repin the two other rename-sensitive source/domain hash pins (bcpack parity & shader_cache body_digest).
    $touched = [System.Collections.Generic.List[string]]::new()
    Push-Location $Dir
    try {
        # 1. rebar-formats bcpack::parity::cache_identity_matches_the_reference
        $bcFile = Join-Path $Dir 'crates\rebar-formats\src\bcpack\parity.rs'
        if (Test-Path -LiteralPath $bcFile) {
            $prev = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                $out = (& cargo test -p rebar-formats --lib bcpack::parity::cache_identity_matches_the_reference --locked 2>&1) -join "`n"
                $fmtCode = $LASTEXITCODE
            } finally {
                $ErrorActionPreference = $prev
            }
            if ($fmtCode -ne 0 -and $out -match 'left:\s*\[(\d+),\s*(\d+)\]\s*\r?\n\s*right:\s*\[(\d+),\s*(\d+)\]') {
                $a0 = [uint64]$Matches[1]; $a1 = [uint64]$Matches[2]
                $h0 = '0x' + ($a0.ToString('x16') -replace '(.{4})(?!$)', '$1_')
                $h1 = '0x' + ($a1.ToString('x16') -replace '(.{4})(?!$)', '$1_')
                $src = [IO.File]::ReadAllText($bcFile)
                $next = [regex]::Replace($src, '\[0x[0-9a-f_]+,\s*0x[0-9a-f_]+\]', "[$h0, $h1]", 1)
                if ($next -ne $src) {
                    [IO.File]::WriteAllText($bcFile, $next, [Text.UTF8Encoding]::new($false))
                    [void]$touched.Add('crates/rebar-formats/src/bcpack/parity.rs')
                    Write-Host "   updated bcpack parity IDENTITY pin -> [$h0, $h1]" -ForegroundColor Yellow
                }
            }
        }
        # 2. rebar-gpu shader_cache::tests::body_digest_golden_per_format
        $scFile = Join-Path $Dir 'crates\rebar-gpu\src\shader_cache.rs'
        if (Test-Path -LiteralPath $scFile) {
            $prev = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                $out = (& cargo test -p rebar-gpu --lib shader_cache::tests::body_digest_golden_per_format --locked 2>&1) -join "`n"
                $scCode = $LASTEXITCODE
            } finally {
                $ErrorActionPreference = $prev
            }
            if ($scCode -ne 0 -and $out -match 'left:\s*\((\d+),\s*(\d+)\)\s*\r?\n\s*right:\s*\((\d+),\s*(\d+)\)') {
                $fmt = $Matches[1]; $actual = $Matches[2]
                $fmtNum = ([regex]::Replace($actual, '\B(?=(\d{3})+(?!\d))', '_'))
                $src = [IO.File]::ReadAllText($scFile)
                $next = [regex]::Replace($src, 'assert_eq!\(\(FORMAT,\s*word\),\s*\(\d+,\s*[0-9_]+\)\);', "assert_eq!((FORMAT, word), ($fmt, $fmtNum));", 1)
                if ($next -ne $src) {
                    [IO.File]::WriteAllText($scFile, $next, [Text.UTF8Encoding]::new($false))
                    [void]$touched.Add('crates/rebar-gpu/src/shader_cache.rs')
                    Write-Host "   updated shader_cache body_digest pin -> ($fmt, $fmtNum)" -ForegroundColor Yellow
                }
            }
        }
        # 3. rebar-gpu pipeline::inline_v2::tests::legacy_v1_fingerprint hashes pipeline.rs, so it has two
        # pins: one for CRLF checkouts and one for LF. Repin the variant this checkout runs, then run the other
        # by flipping pipeline.rs's line endings for one test and putting the file back.
        $ivFile = Join-Path $Dir 'crates\rebar-gpu\src\pipeline\inline_v2.rs'
        $plFile = Join-Path $Dir 'crates\rebar-gpu\src\pipeline.rs'
        if ((Test-Path -LiteralPath $ivFile) -and (Test-Path -LiteralPath $plFile)) {
            $plBytes = [IO.File]::ReadAllBytes($plFile)
            try {
                foreach ($flip in @($false, $true)) {
                    if ($flip) {
                        $plText = [Text.Encoding]::UTF8.GetString($plBytes)
                        $other = if ($plText.Contains("`r`n")) { $plText.Replace("`r`n", "`n") } else { $plText.Replace("`n", "`r`n") }
                        [IO.File]::WriteAllBytes($plFile, [Text.UTF8Encoding]::new($false).GetBytes($other))
                    }
                    $prev = $ErrorActionPreference
                    $ErrorActionPreference = 'Continue'
                    try {
                        $out = (& cargo test -p rebar-gpu --lib pipeline::inline_v2::tests::legacy_v1_fingerprint --locked 2>&1) -join "`n"
                        $ivCode = $LASTEXITCODE
                    } finally {
                        $ErrorActionPreference = $prev
                    }
                    if ($ivCode -ne 0 -and $out -match 'left:\s*"([0-9a-f]{64})"\s*\r?\n\s*right:\s*"([0-9a-f]{64})"') {
                        $actual = $Matches[1]; $old = $Matches[2]
                        $ivBytes = [IO.File]::ReadAllBytes($ivFile)
                        $src = [Text.Encoding]::UTF8.GetString($ivBytes)
                        $next = $src.Replace($old, $actual)
                        if ($next -ne $src) {
                            [IO.File]::WriteAllBytes($ivFile, [Text.UTF8Encoding]::new($false).GetBytes($next))
                            if (-not $touched.Contains('crates/rebar-gpu/src/pipeline/inline_v2.rs')) { [void]$touched.Add('crates/rebar-gpu/src/pipeline/inline_v2.rs') }
                            Write-Host "   updated inline_v2 legacy fingerprint pin -> $actual" -ForegroundColor Yellow
                        }
                    }
                }
            } finally {
                [IO.File]::WriteAllBytes($plFile, $plBytes)
            }
        }
    } finally {
        Pop-Location
    }
    return $touched.ToArray()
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
$prev = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try {
    $mergeOut = & git -C $Repo merge --no-ff --no-edit -m $mergeMsg $renamedSha 2>&1
    $mergeCode = $LASTEXITCODE
} finally {
    $ErrorActionPreference = $prev
}
if ($mergeCode -ne 0) {
    # Only allow automatic resolution if conflicts are limited to rename-pinned test files.
    $pinFiles = @(
        'crates/rebar-gpu/tests/v072_cache_compat.rs',
        'crates/rebar-formats/src/bcpack/parity.rs',
        'crates/rebar-gpu/src/shader_cache.rs',
        'crates/rebar-gpu/src/pipeline/inline_v2.rs'
    )
    $unmerged = @(& git -C $Repo diff --name-only --diff-filter=U)
    $unexpected = @($unmerged | Where-Object { $pinFiles -notcontains $_ })
    if ($unmerged.Count -gt 0 -and $unexpected.Count -eq 0) {
        Write-Host "   auto-resolving rename-pinned file(s) from upstream (will repin next): $($unmerged -join ', ')" -ForegroundColor Yellow
        foreach ($f in $unmerged) {
            Invoke-Git $Repo @('checkout', '--theirs', '--', $f) | Out-Null
            Invoke-Git $Repo @('add', '--', $f) | Out-Null
        }
        Invoke-Git $Repo @('commit', '-m', $mergeMsg) | Out-Null
    } else {
        throw "Merge conflict on unexpected file(s): $($unmerged -join ', ')`n$($mergeOut -join "`n")"
    }
}

# 5. Auto-repin rename-sensitive source/domain hash pins if shifted.
# Run bcpack + shader_cache BEFORE v072_cache_compat because v072 hashes shader_cache.rs.
if (-not $NoRepin) {
    $toCommit = [System.Collections.Generic.List[string]]::new()
    foreach ($f in @(Invoke-RepinRenamePins $Repo)) {
        [void]$toCommit.Add($f)
    }
    if (Invoke-RepinCacheCompat $Repo $shortSha) {
        [void]$toCommit.Add('crates/rebar-gpu/tests/v072_cache_compat.rs')
    }
    if ($toCommit.Count -gt 0) {
        $paths = $toCommit.ToArray()
        Invoke-Git $Repo (@('add', '--') + $paths) | Out-Null
        Invoke-Git $Repo (@('commit', '-m', "Repin rename-sensitive hashes for vodka $shortSha", '--') + $paths) | Out-Null
    }
}

# 5b. What's New must name this version. Missing notes are generated from the upstream changelog;
# existing hand-written pages are left as they are.
Write-Host '>> updating launcher What''s New notes' -ForegroundColor Cyan
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'update-relnotes.ps1') -Repo $Repo -Changelog (Join-Path $VodkaSource 'CHANGELOG.md')
if ($LASTEXITCODE -ne 0) {
    throw "update-relnotes.ps1 failed ($LASTEXITCODE)"
}
$noteDirty = @(& git -C $Repo status --porcelain -- 'launcher/relnotes')
if ($noteDirty.Count -gt 0) {
    Invoke-Git $Repo @('add', '--', 'launcher/relnotes') | Out-Null
    Invoke-Git $Repo @('commit', '-m', "Update What's New notes for vodka $shortSha", '--', 'launcher/relnotes') | Out-Null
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
