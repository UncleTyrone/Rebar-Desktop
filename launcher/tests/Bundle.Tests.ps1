# tests/Bundle.Tests.ps1: "Dump logs". Redaction rules on synthetic names, then a synthetic run
# folder holding this machine's real profile path, user name and computer name (in game.log and
# in JSON), screenshots, a capture folder and saves: checks what goes in, what stays out, that
# nothing personal is left and what MANIFEST.txt says. Temp folders only; nothing is uploaded and
# Explorer is not opened.

Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem

function Read-ZipTexts([string]$ZipPath) {
    # Every entry of the zip: name -> text (UTF-8).
    $texts = [ordered]@{}
    $zip = [IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        foreach ($entry in $zip.Entries) {
            $reader = New-Object IO.StreamReader $entry.Open(), ([Text.Encoding]::UTF8)
            try { $texts[$entry.FullName] = $reader.ReadToEnd() } finally { $reader.Dispose() }
        }
    } finally { $zip.Dispose() }
    $texts
}

# ---------------------------------------------------------------- redaction rules (synthetic names)

$rules = New-RedactionRules -ProfilePath 'C:\Users\user1' -UserName 'user1' -ComputerName 'HOST-01'
$counts = New-RedactionCounts
$text = 'open C:\Users\user1\AppData\x; json "C:\\USERS\\USER1\\Desktop"; fwd c:/users/User1/y; user=USER1; host host-01; user1z stays; $1 too'
$out = Get-RedactedText $text $rules $counts
Assert-Equal 'open %USERPROFILE%\AppData\x; json "%USERPROFILE%\\Desktop"; fwd %USERPROFILE%/y; user=<user>; host <pc>; user1z stays; $1 too' $out "profile path in plain, JSON-escaped and slash form, user and computer names, any case"
Assert-Equal 3 $counts.profile "profile path count"
Assert-Equal 1 $counts.user "user name count (the profile path's copy is not counted twice)"
Assert-Equal 1 $counts.pc "computer name count"

$rules = New-RedactionRules -ProfilePath 'C:\Users\user2' -UserName 'user2' -ComputerName 'USER2-HOST'
$counts = New-RedactionCounts
Assert-Equal "<pc> and <user>" (Get-RedactedText "USER2-HOST and user2" $rules $counts) "a computer name that holds the user name is replaced whole"
Assert-Equal 0 @(New-RedactionRules -ProfilePath "" -UserName "" -ComputerName "").Count "empty values make no rules"
$rules = New-RedactionRules -ProfilePath 'C:\Users\a.b+c' -UserName 'a.b+c' -ComputerName 'HOST02'
$counts = New-RedactionCounts
Assert-Equal "%USERPROFILE%\x axb+c" (Get-RedactedText 'C:\Users\a.b+c\x axb+c' $rules $counts) "regex characters in a name are taken literally"

# A block boundary never splits a match: a 5 MB text with the path at the 4 MiB mark.
$rules = New-RedactionRules -ProfilePath 'C:\Users\user1' -UserName 'user1' -ComputerName 'HOST-01'
$big = New-Object Text.StringBuilder
[void]$big.Append(("x" * 99 + "`n") * 41943)   # 4,194,300 characters
[void]$big.Append("tail C:\Users\user1\end`n")
[void]$big.Append(("y" * 99 + "`n") * 10000)
$src = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($big.ToString()))
$dst = New-Object IO.MemoryStream
$counts = New-RedactionCounts
$written = Copy-RedactedText $src $dst $rules $counts
$copied = [Text.Encoding]::UTF8.GetString($dst.ToArray())
Assert-Equal 1 $counts.profile "a match across the first block's end is found"
Assert-True ($copied.Contains("tail %USERPROFILE%\end`n") -and $copied.Length -eq ($big.Length - 'C:\Users\user1'.Length + '%USERPROFILE%'.Length)) "streamed copy keeps every line"
Assert-Equal ([long]$dst.ToArray().Length) $written "bytes written are counted"

# A line longer than a block, with no line end to cut at: a name across the cut (4,193,280, the
# first block's length less the 1024 characters kept) is still replaced, as is a control copy.
$rules = New-RedactionRules -ProfilePath 'C:\Users\user03' -UserName 'user03' -ComputerName 'HOST-01'
$long = New-Object Text.StringBuilder
[void]$long.Append("x" * 4193276).Append("-user03-").Append("y" * 20000).Append("`nshort line by user03`n")
$src = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($long.ToString()))
$dst = New-Object IO.MemoryStream
$counts = New-RedactionCounts
[void](Copy-RedactedText $src $dst $rules $counts)
$copied = [Text.Encoding]::UTF8.GetString($dst.ToArray())
Assert-False ($copied.Contains("user03")) "a name across a block cut with no line end is redacted"
Assert-Equal 2 $counts.user "both copies of the name are counted"
Assert-Equal ($long.Length - 2 * 'user03'.Length + 2 * '<user>'.Length) $copied.Length "the long line is copied whole"
Assert-Equal 4193277 (Get-RedactionCut ("x" * 4193276 + "-user03-" + "y" * 2000) 4193280 $rules) "the cut moves back to the start of a match across it"
Assert-Equal 100 (Get-RedactionCut ("x" * 4000) 100 $rules) "a cut no match crosses stays"

foreach ($odd in "null", "[1, 2]", '"text"') {
    $oddRun = New-TempDir "odd run"
    [IO.File]::WriteAllText([IO.Path]::Combine($oddRun, "result.json"), $odd)
    $oddSha = "unset"
    Assert-NoThrow { $script:oddSha = Get-RunExeSha $oddRun } "a result.json holding $odd does not throw"
    Assert-Equal "" $oddSha "and gives no build hash ($odd)"
}

# ---------------------------------------------------------------- a synthetic run with real names

$profilePath = $env:USERPROFILE
$userName = $env:USERNAME
$pcName = $env:COMPUTERNAME
$root = New-TempDir "bundle [b]"
$folders = [ordered]@{
    Root = $root; GameDir = [IO.Path]::Combine($root, "Game Files"); SourceDir = ""; FidelityFxDir = ""
    DataDir = [IO.Path]::Combine($root, "data"); CacheDir = [IO.Path]::Combine($root, "cache")
}
[void][IO.Directory]::CreateDirectory($folders.GameDir)
[IO.File]::WriteAllText([IO.Path]::Combine($folders.GameDir, "MicrosoftGame.config"), '<?xml version="1.0"?><Game configVersion="1"><TitleId>0x1A2B3C4D</TitleId></Game>')
$titleDir = [IO.Path]::Combine($folders.DataDir, "1A2B3C4D")
[void][IO.Directory]::CreateDirectory([IO.Path]::Combine($titleDir, "saves", "0009000000000001"))
[IO.File]::WriteAllText([IO.Path]::Combine($titleDir, "saves", "0009000000000001", "slot.dat"), "save data")
[IO.File]::WriteAllText([IO.Path]::Combine($titleDir, "crashes.log"), "crash in $profilePath\AppData\Local\x.dll on $pcName`r`n")

$runsDir = [IO.Path]::Combine($root, "runs")
$runDir = [IO.Path]::Combine($runsDir, "20261128-101500-play [x]")
[void][IO.Directory]::CreateDirectory([IO.Path]::Combine($runDir, "shots"))
[void][IO.Directory]::CreateDirectory([IO.Path]::Combine($runDir, "capture"))
[void][IO.Directory]::CreateDirectory([IO.Path]::Combine($runsDir, "20261127-090000-play"))
$fwdProfile = $profilePath.Replace("\", "/")
$gameLog = @(
    "2026-11-28T10:15:00Z INFO rebar: data dir $profilePath\AppData\Local\rebar"
    "2026-11-28T10:15:01Z INFO rebar: upper $($profilePath.ToUpperInvariant())\DOCS"
    "2026-11-28T10:15:02Z INFO rebar: slash $fwdProfile/Documents"
    "2026-11-28T10:15:03Z INFO rebar: user=$userName"
    "2026-11-28T10:15:04Z INFO rebar: host $($pcName.ToLowerInvariant())"
) -join "`r`n"
[IO.File]::WriteAllText([IO.Path]::Combine($runDir, "game.log"), $gameLog + "`r`n")
[IO.File]::WriteAllText([IO.Path]::Combine($runDir, "game.out"), "out`r`n")
[IO.File]::WriteAllLines([IO.Path]::Combine($runDir, "env.txt"), [string[]]@("REBAR_GAME_DIR=$profilePath\Desktop\Game Files", "REBAR_LOG=info"))
$exePath = [IO.Path]::Combine($profilePath, "Desktop", "b [1]", "rebar.exe")
Write-JsonFile ([ordered]@{ run = "20261128-101500-play [x]"; exe = $exePath; exe_sha256 = "ab" * 32; notes = @("on $pcName as $userName") }) ([IO.Path]::Combine($runDir, "result.json"))
[IO.File]::WriteAllText([IO.Path]::Combine($runDir, "mem.tsv"), "t`tworking_gb`r`n0`t1.00`r`n")
[IO.File]::WriteAllText([IO.Path]::Combine($runDir, "evidence-errors.txt"), "3`tcopy failed`r`n")
[IO.File]::WriteAllBytes([IO.Path]::Combine($runDir, "shots", "shot-0001.png"), [byte[]](137, 80, 78, 71, 1, 2, 3))
[IO.File]::WriteAllBytes([IO.Path]::Combine($runDir, "capture", "frame-0001.bin"), [byte[]](1, 2, 3))
[IO.File]::WriteAllText([IO.Path]::Combine($runDir, "dump_targets-0001.dds"), "dump")

Assert-Equal $runDir (Get-LastRunDir $runsDir) "the last run is the newest folder"
Assert-Equal "" (Get-LastRunDir ([IO.Path]::Combine($root, "none"))) "no runs folder gives no last run"

$dest = [IO.Path]::Combine($root, "desk [d]")
$preview = Get-LogBundlePreview -RunDir $runDir -Folders $folders -DestinationDir $dest
$names = @($preview.Files | ForEach-Object { $_.Name })
Assert-Equal @("game.log", "game.out", "env.txt", "result.json", "mem.tsv", "evidence-errors.txt", "crashes.log", "system.txt") $names "preview lists the logs, crashes.log and system.txt"
Assert-Equal ([IO.Path]::Combine($dest, "rebar-logs-20261128-101500-play [x].zip")) $preview.ZipPath "zip is named after the run"
$out = @($preview.Excluded | ForEach-Object { "$($_.Name)=$($_.Reason)" })
Assert-Equal @("capture\=capture or dump output", "shots\=1 screenshots, not ticked", "dump_targets-0001.dds=capture or dump output") $out "preview names what stays out and why"
Assert-Throws { Get-LogBundlePreview -RunDir ([IO.Path]::Combine($runsDir, "gone")) -Folders $folders -DestinationDir $dest } "a missing run folder throws"

$result = Write-LogBundle -RunDir $runDir -Folders $folders -DestinationDir $dest -GameCheckSummary "Checked 3 files against 1.0: all OK"
Assert-True ([IO.File]::Exists($result.Path)) "the zip is written"
Assert-False ([IO.File]::Exists($result.Path + ".partial")) "no partial file is left"
$texts = Read-ZipTexts $result.Path
Assert-Equal @("game.log", "game.out", "env.txt", "result.json", "mem.tsv", "evidence-errors.txt", "crashes.log", "system.txt", "MANIFEST.txt") @($texts.Keys) "zip holds exactly the logs, system.txt and MANIFEST.txt"

$leaks = New-Object System.Collections.Generic.List[string]
$profileForms = @($profilePath, $profilePath.Replace("\", "\\"), $fwdProfile)
foreach ($name in $texts.Keys) {
    foreach ($form in $profileForms) { if ($texts[$name].IndexOf($form, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $leaks.Add("$name has the profile path") } }
    foreach ($word in $userName, $pcName) {
        if ($texts[$name] -match ('(?<![A-Za-z0-9])' + [regex]::Escape($word) + '(?![A-Za-z0-9])')) { $leaks.Add("$name has a name") }
    }
}
Assert-Equal 0 $leaks.Count "no profile path, user name or computer name is left in any file ($($leaks -join '; '))"
Assert-True ($texts["game.log"].Contains("%USERPROFILE%\AppData\Local\rebar") -and $texts["game.log"].Contains("%USERPROFILE%/Documents")) "game.log paths become %USERPROFILE%"
$gameCounts = @($result.Files | Where-Object { $_.Name -eq "game.log" })[0].Redacted
Assert-Equal 3 $gameCounts.profile "game.log: three profile paths redacted"
Assert-Equal 2 ($gameCounts.user + $gameCounts.pc) "game.log: the user and computer names redacted"
$parsed = $texts["result.json"] | ConvertFrom-Json
Assert-Equal "%USERPROFILE%\Desktop\b [1]\rebar.exe" $parsed.exe "result.json stays valid JSON with the escaped path redacted"
Assert-True ($parsed.notes[0] -match '^on <(pc|user)>') "names inside JSON strings are redacted"
Assert-True ($texts["env.txt"].Contains("REBAR_GAME_DIR=%USERPROFILE%\Desktop\Game Files")) "env.txt is redacted"
Assert-True ($texts["crashes.log"].Contains("%USERPROFILE%\AppData") -and $texts["crashes.log"].Contains("<pc>")) "crashes.log comes from the data folder, redacted"
$sys = $texts["system.txt"]
Assert-True ($sys -match '(?m)^Windows: .+build \d+' -and $sys -match '(?m)^CPU: .+threads' -and $sys -match '(?m)^RAM: [0-9.,]+ GB' -and $sys -match '(?m)^GPU: .+, driver ') "system.txt has Windows build, CPU, RAM and GPU with driver"
Assert-True ($sys.Contains("Build SHA-256: " + ("ab" * 32)) -and $sys.Contains("Game check: Checked 3 files against 1.0: all OK") -and $sys.Contains("Rebar $(Get-RebarVersion)")) "system.txt has the build hash, game check and launcher version"
$manifest = $texts["MANIFEST.txt"]
Assert-True ($manifest -match '(?m)^game\.log\s+[0-9,]+\s+3\s+\d+\s+\d+') "manifest lists game.log with its profile count"
Assert-True ($manifest -match '(?m)^system\.txt\s+[0-9,]+' -and $manifest -match '(?m)^total redacted\s+\d+') "manifest lists system.txt and the totals"
Assert-True ($manifest.Contains("shots\: 1 screenshots, not ticked") -and $manifest.Contains("capture\: capture or dump output")) "manifest says what was left out"
Assert-False ($manifest.Contains("slot.dat") -or ($texts.Keys -contains "saves")) "saves are never included"

$again = Write-LogBundle -RunDir $runDir -Folders $folders -DestinationDir $dest -IncludeScreenshots
$keys = @((Read-ZipTexts $again.Path).Keys)
Assert-True ($keys -contains "shots/shot-0001.png") "screenshots go in when ticked (an older zip is replaced)"
Assert-False (@($keys | Where-Object { $_ -match 'capture|frame-0001|dump' }).Count -gt 0) "capture and dump outputs stay out even with screenshots"
$zip = [IO.Compression.ZipFile]::OpenRead($again.Path)
try { $shot = New-Object byte[] 7; $s = $zip.GetEntry("shots/shot-0001.png").Open(); try { [void]$s.Read($shot, 0, 7) } finally { $s.Dispose() } } finally { $zip.Dispose() }
Assert-Equal "137,80,78,71,1,2,3" ($shot -join ",") "screenshots are copied byte for byte"
Assert-True (@((Get-LogBundlePreview -RunDir $runDir -Folders $folders -DestinationDir $dest -IncludeScreenshots).Notes | Where-Object { $_ -match 'show the game' }).Count -eq 1) "the preview warns that screenshots show the game"

# ---------------------------------------------------------------- the size cap

$capRun = [IO.Path]::Combine($runsDir, "20261128-120000-play")
[void][IO.Directory]::CreateDirectory($capRun)
$lines = @(1..100 | ForEach-Object { "line {0:D3} {1}" -f $_, ("p" * 40) })
[IO.File]::WriteAllText([IO.Path]::Combine($capRun, "game.log"), ($lines -join "`n") + "`n")
$capPreview = Get-LogBundlePreview -RunDir $capRun -Folders $folders -DestinationDir $dest -CapBytes 1000
Assert-True ($capPreview.Files[0].Note -match '^cut to its last' -and @($capPreview.Notes | Where-Object { $_ -match 'over the' }).Count -eq 1) "the preview says game.log is over the cap"
$capped = Write-LogBundle -RunDir $capRun -Folders $folders -DestinationDir $dest -CapBytes 1000
$capText = (Read-ZipTexts $capped.Path)["game.log"]
Assert-True ($capText.Length -le 1000 -and $capText.EndsWith("line 100 " + ("p" * 40) + "`n") -and $capText -match '^line \d{3} p{40}\n') "over the cap, only the last whole lines of game.log are kept"
Assert-True ((Read-ZipTexts $capped.Path)["MANIFEST.txt"] -match 'game\.log.+cut to its last') "the manifest says game.log was cut"

# ---------------------------------------------------------------- nothing saved

Assert-Equal "No logs saved. Turn on Save run logs, play, then Dump logs." (Get-NoRunLogsText $false) "with run logs off, Dump logs says how to get a log"
Assert-Equal "No logs saved yet. Play a game, then Dump logs." (Get-NoRunLogsText $true) "with run logs on but no run yet, it says to play first"
Assert-Equal "" (Get-LastRunDir ([IO.Path]::Combine($root, "no runs here"))) "no runs folder gives no run to dump"
