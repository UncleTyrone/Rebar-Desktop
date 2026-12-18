# tests/GameCheck.Tests.ps1: the game file check on a synthetic game folder (temp files only):
# reading the reference, key file discovery, OK / DIFFERENT / MISSING / EXTRA, the summary, the
# background job with progress, and the cache with its re-check rule.

function Write-TestFile([string]$Path, [string]$Text) { [IO.File]::WriteAllText($Path, $Text) }

function New-TestReference([string]$Dir, $Files, [string]$Version = "9.9.9") {
    # A known-good.json for $Files (name -> full path) as they are now, written to $Dir.
    $entries = @()
    foreach ($name in $Files.Keys) {
        $entries += [ordered]@{ path = $name; size = (New-Object System.IO.FileInfo $Files[$name]).Length; sha256 = (Get-FileSha256 $Files[$name]).ToUpperInvariant() }
    }
    $path = [IO.Path]::Combine($Dir, "known-good.json")
    Write-JsonFile ([ordered]@{ title = ""; titleId = "0000ABCD"; version = $Version; files = $entries }) $path
    $path
}

function Find-Row($Result, [string]$Path) { @($Result.Rows | Where-Object { $_.Path -eq $Path })[0] }

# ---------------------------------------------------------------- the shipped reference

# The launcher ships no game file list (it is derived from the game, so it is never in the repository).
# With a list at data/known-good.json (the owner supplies one) it is read; without one, reading it fails
# cleanly and the launcher goes on without a check.
$shippedPath = Get-KnownGoodPath $RebarAppRoot
if ([IO.File]::Exists($shippedPath)) {
    $shipped = Read-KnownGood $shippedPath
    Assert-True (@($shipped.Files).Count -gt 0) "data/known-good.json loads"
    Assert-True ($shipped.Version -match '^\d+(\.\d+)+$') "the supplied reference has a version"
    Assert-Equal 0 @($shipped.Files | Where-Object { $_.Path -match '[\\/:]' }).Count "the supplied reference holds file names only"
    Assert-Equal 0 @($shipped.Files | Where-Object { $_.Sha256 -notmatch '^[0-9a-f]{64}$' }).Count "reference hashes are read as lower-case hex"
} else {
    $threw = $false; try { [void](Read-KnownGood $shippedPath) } catch { $threw = $true }
    Assert-True $threw "no data/known-good.json: reading it fails instead of returning an empty list"
}

# ---------------------------------------------------------------- reading a reference

$root = New-TempDir "gamecheck [g]"
$bad = [IO.Path]::Combine($root, "bad.json")
$goodSha = "a" * 64
$badCases = [ordered]@{
    "a path with a folder"   = '{"version":"1","files":[{"path":"sub\\a.dll","size":1,"sha256":"' + $goodSha + '"}]}'
    "a parent path"          = '{"version":"1","files":[{"path":"..","size":1,"sha256":"' + $goodSha + '"}]}'
    "a drive path"           = '{"version":"1","files":[{"path":"C:a.dll","size":1,"sha256":"' + $goodSha + '"}]}'
    "a short hash"           = '{"version":"1","files":[{"path":"a.dll","size":1,"sha256":"abc"}]}'
    "an entry without size"  = '{"version":"1","files":[{"path":"a.dll","sha256":"' + $goodSha + '"}]}'
    "no files"               = '{"version":"1","files":[]}'
    "no version"             = '{"files":[{"path":"a.dll","size":1,"sha256":"' + $goodSha + '"}]}'
    "not JSON"               = 'nope'
}
foreach ($case in $badCases.Keys) {
    Write-TestFile $bad $badCases[$case]
    Assert-Throws { Read-KnownGood $bad } "a reference with $case is refused"
}
Assert-Throws { Read-KnownGood ([IO.Path]::Combine($root, "none.json")) } "a missing reference throws"

# ---------------------------------------------------------------- a synthetic game folder

$game = [IO.Path]::Combine($root, "Game [Files]")
[void][IO.Directory]::CreateDirectory([IO.Path]::Combine($game, "sub"))
$f = [ordered]@{
    "game_scarlett_master.exe" = [IO.Path]::Combine($game, "game_scarlett_master.exe")
    "MicrosoftGame.Config"     = [IO.Path]::Combine($game, "MicrosoftGame.Config")
    "a.dll"                    = [IO.Path]::Combine($game, "a.dll")
    "B.DLL"                    = [IO.Path]::Combine($game, "B.DLL")
}
Write-TestFile $f["game_scarlett_master.exe"] "exe bytes"
Write-TestFile $f["MicrosoftGame.Config"] "<Game><TitleId>0000ABCD</TitleId></Game>"
Write-TestFile $f["a.dll"] "aaaa"
Write-TestFile $f["B.DLL"] "bbbb"
Write-TestFile ([IO.Path]::Combine($game, "readme.txt")) "not a key file"
Write-TestFile ([IO.Path]::Combine($game, "old.dllold")) "not a dll"
Write-TestFile ([IO.Path]::Combine($game, "sub\deep.dll")) "not in the root"
$refPath = New-TestReference $root $f
$ref = Read-KnownGood $refPath

Assert-Equal @("a.dll", "B.DLL", "game_scarlett_master.exe", "MicrosoftGame.Config") @(Get-GameKeyFiles $game | ForEach-Object { $_.Name }) "key files: the exe, the config and root DLLs only"
Assert-Equal 0 @(Get-GameKeyFiles ([IO.Path]::Combine($root, "nowhere"))).Count "a missing game folder has no key files"
Assert-Equal 4 @($ref.Files).Count "the reference reads every entry"
Assert-Equal "9.9.9" $ref.Version "the reference version"

$ok = Test-GameFiles $ref $game
Assert-True $ok.Passed "an unchanged copy passes"
Assert-Equal @("OK", "OK", "OK", "OK") @($ok.Rows | ForEach-Object { $_.Result }) "every file is OK"
Assert-Equal "Checked 4 files against 9.9.9: all OK" (Get-GameCheckSummary $ok) "the summary of a pass"
$exeRow = Find-Row $ok "game_scarlett_master.exe"
Assert-Equal (Get-FileSha256 $f["game_scarlett_master.exe"]) $exeRow.Sha256 "a row holds the full hash"
Assert-Equal $exeRow.Sha256.Substring(0, 12) $exeRow.Short "a row holds the short hash"
Assert-Equal 9 $exeRow.Size "a row holds the size"

$lowerPath = [IO.Path]::Combine($root, "lower.json")
Write-TestFile $lowerPath ([IO.File]::ReadAllText($refPath).Replace('"MicrosoftGame.Config"', '"microsoftgame.config"'))
$lowerRef = Read-KnownGood $lowerPath
$config = Find-Row (Test-GameFiles $lowerRef $game) "microsoftgame.config"
Assert-Equal "OK" $config.Result "the config matches whatever its case"

# Same size, other bytes; longer; gone; and an unlisted DLL.
Write-TestFile $f["B.DLL"] "BBBB"
Write-TestFile $f["a.dll"] "aaaaa"
[IO.File]::Delete($f["MicrosoftGame.Config"])
Write-TestFile ([IO.Path]::Combine($game, "extra.dll")) "extra"
$changed = Test-GameFiles $ref $game
Assert-False $changed.Passed "a changed copy fails"
Assert-Equal "DIFFERENT" (Find-Row $changed "B.DLL").Result "same size, other bytes is DIFFERENT"
Assert-Equal "hash differs" (Find-Row $changed "B.DLL").Detail "the hash difference is named"
Assert-Equal "DIFFERENT" (Find-Row $changed "a.dll").Result "another size is DIFFERENT"
Assert-Equal "size 5, expected 4" (Find-Row $changed "a.dll").Detail "the size difference is named"
Assert-Equal "MISSING" (Find-Row $changed "MicrosoftGame.Config").Result "a removed file is MISSING"
Assert-Equal "" (Find-Row $changed "MicrosoftGame.Config").Sha256 "a missing file has no hash"
Assert-Equal "EXTRA" (Find-Row $changed "extra.dll").Result "an unlisted DLL is EXTRA"
Assert-Equal "extra.dll" @($changed.Rows)[-1].Path "extras come after the listed files"
Assert-Equal "Checked 5 files against 9.9.9: 2 different, 1 missing, 1 extra" (Get-GameCheckSummary $changed) "the summary counts each result"

Write-TestFile $f["B.DLL"] "bbbb"
Write-TestFile $f["a.dll"] "aaaa"
Write-TestFile $f["MicrosoftGame.Config"] "<Game><TitleId>0000ABCD</TitleId></Game>"
$extraOnly = Test-GameFiles $ref $game
Assert-True $extraOnly.Passed "an extra DLL alone is a warning, not a failure"
Assert-Equal "Checked 5 files against 9.9.9: 1 extra" (Get-GameCheckSummary $extraOnly) "the summary of a pass with an extra"
[IO.File]::Delete([IO.Path]::Combine($game, "extra.dll"))

$progress = [hashtable]::Synchronized(@{})
[void](Test-GameFiles $ref $game $null $progress)
Assert-True ($progress.Total -eq 4 -and $progress.Done -eq 4 -and $progress.Rows.Count -eq 4 -and $progress.Current -eq "") "progress counts every file and clears the current one"

$gone = Test-GameFiles $ref ([IO.Path]::Combine($root, "nowhere"))
Assert-Equal 4 $gone.Counts.MISSING "a missing game folder makes every file MISSING"

# ---------------------------------------------------------------- background job

$cache = Read-GameCheckCache ([IO.Path]::Combine($root, "no-cache.json"))
Assert-True ($cache.Hashes.Count -eq 0 -and $null -eq $cache.LastPass) "a missing cache file is an empty cache"
foreach ($odd in "null", "[1, 2]", '"text"', "5") {
    $oddPath = [IO.Path]::Combine($root, "odd-cache.json")
    [IO.File]::WriteAllText($oddPath, $odd)
    $oddCache = $null
    Assert-NoThrow { $script:oddCache = Read-GameCheckCache $oddPath } "a cache file holding $odd does not throw"
    Assert-True ($null -ne $oddCache -and $oddCache.Hashes.Count -eq 0 -and $null -eq $oddCache.LastPass) "and is an empty cache ($odd)"
}
$job = Start-GameCheckJob $ref $game $cache.Hashes
$waited = [System.Diagnostics.Stopwatch]::StartNew()
$sawTotal = $job.Progress.Total
while (-not $job.Handle.IsCompleted -and $waited.Elapsed.TotalSeconds -lt 30) { Start-Sleep -Milliseconds 50 }
Assert-True $job.Handle.IsCompleted "the background check finishes"
$jobResult = Stop-GameCheckJob $job 5000
Assert-Equal 4 $sawTotal "the job knows its total from the start"
Assert-True ($null -ne $jobResult -and $jobResult.Passed) "the background check passes an unchanged copy"
Assert-Equal "" $job.Progress.Error "the background check has no error"
Assert-Equal 4 $job.Progress.Done "the job's progress reaches every file"
Assert-Equal @($ok.Rows | ForEach-Object { $_.Sha256 }) @($jobResult.Rows | ForEach-Object { $_.Sha256 }) "the job hashes like the foreground"
Assert-Equal 4 $cache.Hashes.Count "the job fills the shared hash cache"

# ---------------------------------------------------------------- cache and re-check

$cachePath = [IO.Path]::Combine($root, "work [w]\gamecheck-cache.json")
[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($cachePath))
Assert-Equal $cachePath (Get-GameCheckCachePath @{ Root = [IO.Path]::GetDirectoryName($cachePath) }) "the cache sits in the work folder"
Assert-True (Test-GameCheckNeeded $cache $ref $game) "a check is needed before any pass"
Save-GameCheckCache $cache $jobResult $cachePath
$loaded = Read-GameCheckCache $cachePath
Assert-True ($null -ne $loaded.LastPass) "a pass is saved"
Assert-Equal 4 $loaded.Hashes.Count "the saved cache holds one hash per checked file"
Assert-False (Test-GameCheckNeeded $loaded $ref $game) "no re-check when nothing changed"
Assert-True (Test-GameCheckNeeded $loaded $ref ([IO.Path]::Combine($root, "other"))) "another game folder needs a check"
$otherRef = Read-KnownGood (New-TestReference ([IO.Path]::GetDirectoryName($cachePath)) $f "9.9.10")
Assert-True (Test-GameCheckNeeded $loaded $otherRef $game) "another reference list needs a check"

# The saved keys are Get-FileSha256's: a planted value is used instead of hashing.
$plantKey = @($loaded.Hashes.Keys | Where-Object { $_ -like "*\a.dll|*" })[0]
$loaded.Hashes[$plantKey] = "0" * 64
Assert-Equal "DIFFERENT" (Find-Row (Test-GameFiles $ref $game $loaded.Hashes) "a.dll").Result "the cached hash is used for an unchanged file"
$loaded = Read-GameCheckCache $cachePath

[IO.File]::SetLastWriteTimeUtc($f["a.dll"], [datetime]::UtcNow.AddMinutes(-5))
Assert-True (Test-GameCheckNeeded $loaded $ref $game) "a new modification time needs a check"
$recheck = Test-GameFiles $ref $game $loaded.Hashes
Assert-True $recheck.Passed "touching a file without changing it still passes"
Save-GameCheckCache $loaded $recheck $cachePath
$loaded = Read-GameCheckCache $cachePath
Assert-False (Test-GameCheckNeeded $loaded $ref $game) "a new pass clears the need"

Write-TestFile ([IO.Path]::Combine($game, "new.dll")) "new"
Assert-True (Test-GameCheckNeeded $loaded $ref $game) "an added DLL needs a check"
[IO.File]::Delete([IO.Path]::Combine($game, "new.dll"))
Assert-False (Test-GameCheckNeeded $loaded $ref $game) "removing it again needs none"
$aside = [IO.Path]::Combine($root, "B.DLL.aside")
[IO.File]::Move($f["B.DLL"], $aside)
Assert-True (Test-GameCheckNeeded $loaded $ref $game) "a removed file needs a check"
$failed = Test-GameFiles $ref $game $loaded.Hashes
Save-GameCheckCache $loaded $failed $cachePath
$loaded = Read-GameCheckCache $cachePath
Assert-True ($null -ne $loaded.LastPass) "a failing check keeps the last pass"
Assert-Equal 3 $loaded.Hashes.Count "a failing check saves only the hashes it has"
[IO.File]::Move($aside, $f["B.DLL"])
Assert-False (Test-GameCheckNeeded $loaded $ref $game) "putting the file back needs no re-check"

Write-TestFile $cachePath "{ broken"
$broken = Read-GameCheckCache $cachePath
Assert-True ($null -ne $broken -and $broken.Hashes.Count -eq 0 -and $null -eq $broken.LastPass) "a broken cache file is an empty cache"
