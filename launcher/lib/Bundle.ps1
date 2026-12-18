# lib/Bundle.ps1: "Dump logs". Packs one run folder into a local zip for sharing with the team:
# the run's logs, the data folder's crashes.log and a generated system.txt, each text file with
# the profile path, user name and computer name redacted, plus MANIFEST.txt saying what went in
# and what was redacted. Screenshots only when asked; capture and dump outputs and saves never.
# Nothing is uploaded. Functions only.
#
# The UI calls Get-LogBundlePreview for its confirm dialog, then Write-LogBundle with the same
# arguments, then Show-LogBundle to open Explorer on the zip.

function Get-BundleLogNames {
    # The run folder's files that go in, in this order. Everything else in the run folder stays
    # out (capture and dump outputs among them), so a new runtime output is never shipped by accident.
    @("game.log", "game.out", "env.txt", "result.json", "mem.tsv", "evidence-errors.txt")
}

function Get-BundleCapBytes { 200MB }

function Get-LastRunDir([string]$RunsDir) {
    # The newest run folder (the names start with yyyyMMdd-HHmmss), or "" when there is none.
    if (-not [IO.Directory]::Exists($RunsDir)) { return "" }
    $dirs = @([IO.Directory]::GetDirectories($RunsDir) | Sort-Object -Descending)
    if ($dirs.Count -eq 0) { return "" }
    $dirs[0]
}

function Get-NoRunLogsText([bool]$KeepLogs) {
    # What Dump logs and the empty runs list say when there is no run folder to pack.
    if ($KeepLogs) { return "No logs saved yet. Play a game, then Dump logs." }
    "No logs saved. Turn on Save run logs, play, then Dump logs."
}

# ---------------------------------------------------------------- redaction

function New-RedactionRules([string]$ProfilePath = $env:USERPROFILE, [string]$UserName = $env:USERNAME, [string]$ComputerName = $env:COMPUTERNAME) {
    # The three rules, applied in this order (the profile path holds the user name, so it goes
    # first, and of the other two the longer goes first, as a computer name often holds the user
    # name). All are case-insensitive. A path matches with its backslashes as one "\", as the
    # JSON-escaped "\\" or as "/". The user and computer names match only where no letter or digit
    # touches them, so a short name does not eat ordinary words. An empty value has no rule.
    $opts = [Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [Text.RegularExpressions.RegexOptions]::CultureInvariant
    $rules = New-Object System.Collections.Generic.List[object]
    $profileClean = ([string]$ProfilePath).TrimEnd("\", "/")
    if ($profileClean -ne "") {
        $parts = @($profileClean -split '[\\/]+' | ForEach-Object { [regex]::Escape($_) })
        $pattern = ($parts -join '(?:\\\\|\\|/)') + '(?![A-Za-z0-9])'
        $rules.Add([pscustomobject]@{ Key = "profile"; Label = "profile path"; With = "%USERPROFILE%"; Regex = (New-Object regex $pattern, $opts) })
    }
    $names = @(@("user", "user name", [string]$UserName, "<user>"), @("pc", "computer name", [string]$ComputerName, "<pc>"))
    if ($names[1][2].Length -gt $names[0][2].Length) { $names = @($names[1], $names[0]) }
    foreach ($r in $names) {
        if ([string]$r[2] -eq "") { continue }
        $pattern = '(?<![A-Za-z0-9])' + [regex]::Escape([string]$r[2]) + '(?![A-Za-z0-9])'
        $rules.Add([pscustomobject]@{ Key = $r[0]; Label = $r[1]; With = $r[3]; Regex = (New-Object regex $pattern, $opts) })
    }
    $rules.ToArray()
}

function New-RedactionCounts { [ordered]@{ profile = 0; user = 0; pc = 0 } }

function Get-RedactedText([string]$Text, $Rules, $Counts) {
    # $Text with every rule applied; adds what it replaced to $Counts (New-RedactionCounts).
    foreach ($rule in $Rules) {
        $n = $rule.Regex.Matches($Text).Count
        if ($n -gt 0) {
            $Counts[$rule.Key] += $n
            $Text = $rule.Regex.Replace($Text, $rule.With.Replace('$', '$$'))   # the replacement is literal text
        }
    }
    $Text
}

function Get-RedactionCut([string]$Text, [int]$Cut, $Rules) {
    # $Cut moved back to the start of any match that crosses it, so cutting $Text there splits no
    # name or path (each block is redacted on its own). Matches are looked for from 4096
    # characters before the cut, far longer than any profile path or name.
    do {
        $moved = $false
        foreach ($rule in $Rules) {
            $m = $rule.Regex.Match($Text, [Math]::Max(0, $Cut - 4096))
            while ($m.Success -and $m.Index -lt $Cut) {
                if ($m.Index + $m.Length -gt $Cut) { $Cut = $m.Index; $moved = $true; break }
                $m = $m.NextMatch()
            }
        }
    } while ($moved)
    $Cut
}

function Copy-RedactedText([IO.Stream]$Source, [IO.Stream]$Target, $Rules, $Counts, [switch]$SkipFirstLine) {
    # Streams text from $Source to $Target (UTF-8, no BOM) through the rules, in blocks cut at a
    # line end so no match is split. Returns the bytes written. -SkipFirstLine drops everything up
    # to the first line end (used after seeking into the middle of a file).
    $reader = New-Object IO.StreamReader $Source, ([Text.Encoding]::UTF8), $true, 65536
    $writer = New-Object IO.StreamWriter $Target, (New-Object Text.UTF8Encoding $false), 65536
    $utf8 = New-Object Text.UTF8Encoding $false
    $written = [long]0
    try {
        if ($SkipFirstLine) { [void]$reader.ReadLine() }
        $buf = New-Object char[] 4194304
        $carry = ""
        while ($true) {
            $n = $reader.Read($buf, 0, $buf.Length)
            $text = $carry + [string]::new($buf, 0, $n)
            $carry = ""
            if ($n -gt 0) {
                $cut = $text.LastIndexOf("`n")
                # A block with no line end at all keeps its last 1024 characters for the next one,
                # and any match that crosses that cut goes with them.
                if ($cut -lt 0) { $cut = (Get-RedactionCut $text ([Math]::Max(0, $text.Length - 1024)) $Rules) - 1 }
                $carry = $text.Substring($cut + 1)
                $text = $text.Substring(0, $cut + 1)
            }
            if ($text.Length -gt 0) {
                $out = Get-RedactedText $text $Rules $Counts
                $writer.Write($out)
                $written += $utf8.GetByteCount($out)
            }
            if ($n -eq 0) { break }
        }
        $writer.Flush()
    } finally {
        $writer.Dispose()
        $reader.Dispose()
    }
    $written
}

# ---------------------------------------------------------------- system.txt

function Get-SystemSummaryText([string]$ExeSha = "", [string]$GameCheckSummary = "") {
    # The generated system.txt: Windows build, CPU, RAM, GPUs with driver versions (CIM), the
    # launcher version, the build's SHA-256 and the game check summary. A query that fails says
    # so on its line; it never stops the bundle. No computer or user name is read.
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("Rebar $(Get-RebarVersion)")
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $lines.Add("Windows: $($os.Caption) $($os.OSArchitecture), version $($os.Version) (build $($os.BuildNumber))")
    } catch { $lines.Add("Windows: unknown ($($_.Exception.Message))") }
    try {
        foreach ($cpu in @(Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop)) {
            $lines.Add("CPU: $(([string]$cpu.Name).Trim()), $($cpu.NumberOfCores) cores / $($cpu.NumberOfLogicalProcessors) threads")
        }
    } catch { $lines.Add("CPU: unknown ($($_.Exception.Message))") }
    try {
        $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
        $lines.Add(("RAM: {0:N1} GB" -f ($cs.TotalPhysicalMemory / 1GB)))
    } catch { $lines.Add("RAM: unknown ($($_.Exception.Message))") }
    try {
        $gpus = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop)
        if ($gpus.Count -eq 0) { $lines.Add("GPU: none reported") }
        foreach ($gpu in $gpus) { $lines.Add("GPU: $($gpu.Name), driver $($gpu.DriverVersion)") }
    } catch { $lines.Add("GPU: unknown ($($_.Exception.Message))") }
    if ($ExeSha -eq "") { $ExeSha = "unknown" }
    if ($GameCheckSummary -eq "") { $GameCheckSummary = "not run" }
    $lines.Add("Build SHA-256: $ExeSha")
    $lines.Add("Game check: $GameCheckSummary")
    ($lines -join "`r`n") + "`r`n"
}

function Get-RunExeSha([string]$RunDir) {
    # The build's SHA-256 from the run's result.json, else hashed from the exe it names, else "".
    $resultPath = [IO.Path]::Combine($RunDir, "result.json")
    if (-not [IO.File]::Exists($resultPath)) { return "" }
    try { $result = Read-JsonFile $resultPath } catch { return "" }   # a broken result.json is shipped as it is
    if ($result -isnot [pscustomobject]) { return "" }   # null, a list or a bare value
    $sha = ""; $exe = ""
    if ($result.PSObject.Properties.Name -contains "exe_sha256") { $sha = [string]$result.exe_sha256 }
    if ($result.PSObject.Properties.Name -contains "exe") { $exe = [string]$result.exe }
    if ($sha -eq "" -and $exe -ne "" -and [IO.File]::Exists($exe)) { $sha = Get-FileSha256 $exe }
    $sha
}

# ---------------------------------------------------------------- preview and write

function Get-LogBundlePreview {
    # What Write-LogBundle would put in the zip, for the confirm dialog. Reads sizes only.
    # Returns RunName, ZipPath, Files (Name in the zip, Source, Bytes, Kind text|copy|generated,
    # Note), Excluded (Name, Reason), Notes (sentences for the dialog) and TotalBytes (before
    # redaction and compression).
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$RunDir,
        [Parameter(Mandatory = $true)]$Folders,
        [switch]$IncludeScreenshots,
        [string]$DestinationDir = [Environment]::GetFolderPath("Desktop"),
        [long]$CapBytes = (Get-BundleCapBytes)
    )
    $RunDir = $RunDir.TrimEnd("\")
    if (-not [IO.Directory]::Exists($RunDir)) { throw "The run folder $RunDir does not exist." }
    $runName = [IO.Path]::GetFileName($RunDir)
    $files = New-Object System.Collections.Generic.List[object]
    $excluded = New-Object System.Collections.Generic.List[object]
    $notes = New-Object System.Collections.Generic.List[string]
    $logNames = Get-BundleLogNames

    foreach ($name in $logNames) {
        $path = [IO.Path]::Combine($RunDir, $name)
        if (-not [IO.File]::Exists($path)) { continue }
        $bytes = (New-Object IO.FileInfo $path).Length
        $note = ""
        if ($name -eq "game.log" -and $bytes -gt $CapBytes) {
            $note = "cut to its last {0:N0} MB (it was {1:N0} MB)" -f ($CapBytes / 1MB), ($bytes / 1MB)
            $notes.Add("game.log is over the $([Math]::Round($CapBytes / 1MB)) MB cap: only its last part goes in.")
            $bytes = $CapBytes
        }
        $files.Add([pscustomobject]@{ Name = $name; Source = $path; Bytes = $bytes; Kind = "text"; Note = $note })
    }

    $titleId = Get-TitleId ([string]$Folders.GameDir)
    $crashes = ""
    if ($titleId -ne "") { $crashes = [IO.Path]::Combine([string]$Folders.DataDir, $titleId, "crashes.log") }
    if ($crashes -ne "" -and [IO.File]::Exists($crashes)) {
        $files.Add([pscustomobject]@{ Name = "crashes.log"; Source = $crashes; Bytes = (New-Object IO.FileInfo $crashes).Length; Kind = "text"; Note = "from the data folder" })
    }
    $files.Add([pscustomobject]@{ Name = "system.txt"; Source = ""; Bytes = 0; Kind = "generated"; Note = "Windows, CPU, RAM, GPU and driver, launcher version, build hash, game check" })

    $shotsDir = [IO.Path]::Combine($RunDir, "shots")
    foreach ($dir in @([IO.Directory]::GetDirectories($RunDir) | Sort-Object)) {
        $dirName = [IO.Path]::GetFileName($dir)
        if ($dirName -eq "shots") {
            $shots = @([IO.Directory]::GetFiles($shotsDir, "*.png") | Sort-Object)
            if ($IncludeScreenshots) {
                foreach ($shot in $shots) {
                    $files.Add([pscustomobject]@{ Name = "shots/" + [IO.Path]::GetFileName($shot); Source = $shot; Bytes = (New-Object IO.FileInfo $shot).Length; Kind = "copy"; Note = "screenshot" })
                }
                if ($shots.Count -gt 0) { $notes.Add("$($shots.Count) screenshots go in. Screenshots show the game: share them only where that is fine.") }
            } else {
                $excluded.Add([pscustomobject]@{ Name = "shots\"; Reason = "$($shots.Count) screenshots, not ticked" })
            }
        } else {
            $reason = "not a log folder"
            if ($dirName -match 'capture|dump|xma|audio') { $reason = "capture or dump output" }
            elseif ($dirName -match 'save') { $reason = "saves are never included" }
            $excluded.Add([pscustomobject]@{ Name = "$dirName\"; Reason = $reason })
        }
    }
    foreach ($file in @([IO.Directory]::GetFiles($RunDir) | Sort-Object)) {
        $fileName = [IO.Path]::GetFileName($file)
        if ($logNames -contains $fileName) { continue }
        $reason = "not a log file"
        if ($fileName -match 'capture|dump|xma|audio') { $reason = "capture or dump output" }
        $excluded.Add([pscustomobject]@{ Name = $fileName; Reason = $reason })
    }
    $notes.Add("Your profile path, user name and computer name are replaced in every text file. Nothing is uploaded.")

    $total = [long]0
    foreach ($f in $files) { $total += $f.Bytes }
    [pscustomobject]@{
        RunName    = $runName
        RunDir     = $RunDir
        ZipPath    = [IO.Path]::Combine($DestinationDir, "rebar-logs-$runName.zip")
        Files      = $files.ToArray()
        Excluded   = $excluded.ToArray()
        Notes      = $notes.ToArray()
        TotalBytes = $total
        CapBytes   = $CapBytes
    }
}

function Write-LogBundle {
    # Writes the zip Get-LogBundlePreview describes (same arguments), replacing an older one of the
    # same name only once the new one is complete. Returns Path, Files (Name, Bytes in the zip,
    # Redacted counts, Note) and Redacted (the totals). Throws when the zip cannot be written.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$RunDir,
        [Parameter(Mandatory = $true)]$Folders,
        [switch]$IncludeScreenshots,
        [string]$DestinationDir = [Environment]::GetFolderPath("Desktop"),
        [long]$CapBytes = (Get-BundleCapBytes),
        [string]$GameCheckSummary = ""
    )
    Add-Type -AssemblyName System.IO.Compression
    $preview = Get-LogBundlePreview -RunDir $RunDir -Folders $Folders -IncludeScreenshots:$IncludeScreenshots -DestinationDir $DestinationDir -CapBytes $CapBytes
    $rules = New-RedactionRules
    $done = New-Object System.Collections.Generic.List[object]
    $totals = New-RedactionCounts
    [void][IO.Directory]::CreateDirectory($DestinationDir)
    $partial = $preview.ZipPath + ".partial"
    $zipFile = New-Object IO.FileStream $partial, ([IO.FileMode]::Create), ([IO.FileAccess]::ReadWrite), ([IO.FileShare]::None)
    try {
        $zip = New-Object IO.Compression.ZipArchive $zipFile, ([IO.Compression.ZipArchiveMode]::Create), $true
        try {
            foreach ($f in $preview.Files) {
                $counts = New-RedactionCounts
                $level = [IO.Compression.CompressionLevel]::Optimal
                if ($f.Kind -eq "copy") { $level = [IO.Compression.CompressionLevel]::Fastest }   # PNG is compressed already
                $entryStream = $zip.CreateEntry($f.Name, $level).Open()
                try {
                    if ($f.Kind -eq "generated") {
                        $text = Get-SystemSummaryText -ExeSha (Get-RunExeSha $preview.RunDir) -GameCheckSummary $GameCheckSummary
                        $source = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($text))
                        $bytes = Copy-RedactedText $source $entryStream $rules $counts
                    } else {
                        # Shared, so a game that still writes its log does not block the dump.
                        $source = New-Object IO.FileStream $f.Source, ([IO.FileMode]::Open), ([IO.FileAccess]::Read), ([IO.FileShare]::ReadWrite)
                        if ($f.Kind -eq "copy") {
                            try { $source.CopyTo($entryStream); $bytes = $source.Length } finally { $source.Dispose() }
                        } else {
                            $cut = $source.Length -gt $CapBytes -and $f.Name -eq "game.log"
                            if ($cut) { [void]$source.Seek(-$CapBytes, [IO.SeekOrigin]::End) }
                            $bytes = Copy-RedactedText $source $entryStream $rules $counts -SkipFirstLine:$cut
                        }
                    }
                } finally { $entryStream.Dispose() }
                foreach ($k in @($counts.Keys)) { $totals[$k] += $counts[$k] }
                $done.Add([pscustomobject]@{ Name = $f.Name; Bytes = $bytes; Redacted = $counts; Note = $f.Note })
            }
            $manifestStream = $zip.CreateEntry("MANIFEST.txt").Open()
            try {
                $manifest = Get-BundleManifestText $preview $done.ToArray() $totals $rules
                $bytes = [Text.Encoding]::UTF8.GetBytes((Get-RedactedText $manifest $rules (New-RedactionCounts)))
                $manifestStream.Write($bytes, 0, $bytes.Length)
            } finally { $manifestStream.Dispose() }
        } finally { $zip.Dispose() }
    } catch {
        $zipFile.Dispose()
        if ([IO.File]::Exists($partial)) { [IO.File]::Delete($partial) }
        throw
    }
    $zipFile.Dispose()
    if ([IO.File]::Exists($preview.ZipPath)) { [IO.File]::Delete($preview.ZipPath) }
    [IO.File]::Move($partial, $preview.ZipPath)
    [pscustomobject]@{ Path = $preview.ZipPath; Files = $done.ToArray(); Redacted = $totals; Preview = $preview }
}

function Get-BundleManifestText($Preview, $Files, $Totals, $Rules) {
    # MANIFEST.txt: every file with its size in the zip and its redaction counts, then what was
    # left out and why.
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("Rebar log bundle")
    $lines.Add("Run:      $($Preview.RunName)")
    $lines.Add("Made:     $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') by Rebar $(Get-RebarVersion)")
    $lines.Add("Redacted: " + ((@($Rules) | ForEach-Object { "$($_.Label) -> $($_.With)" }) -join ", ") + " (case-insensitive, in every text file)")
    $lines.Add("")
    $lines.Add(("{0,-28} {1,14} {2,8} {3,6} {4,4}  {5}" -f "file", "bytes", "profile", "user", "pc", "note"))
    foreach ($f in $Files) {
        $lines.Add(("{0,-28} {1,14:N0} {2,8} {3,6} {4,4}  {5}" -f $f.Name, $f.Bytes, $f.Redacted.profile, $f.Redacted.user, $f.Redacted.pc, $f.Note))
    }
    $lines.Add(("{0,-28} {1,14} {2,8} {3,6} {4,4}" -f "total redacted", "", $Totals.profile, $Totals.user, $Totals.pc))
    $lines.Add("")
    $lines.Add("Left out:")
    $lines.Add("  saves, and every capture or dump output (REBAR_CAPTURE, DUMP_TARGETS, XMA_DUMP, AUDIO_CAPTURE)")
    foreach ($x in $Preview.Excluded) { $lines.Add("  $($x.Name): $($x.Reason)") }
    ($lines -join "`r`n") + "`r`n"
}

function Show-LogBundle {
    # Opens Explorer with the zip selected.
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory = $true)][string]$ZipPath)
    if (-not [IO.File]::Exists($ZipPath)) { throw "The zip $ZipPath does not exist." }
    if ($PSCmdlet.ShouldProcess($ZipPath, "show in Explorer")) {
        Start-Process -FilePath "explorer.exe" -ArgumentList ("/select," + (Get-ExplorerArgument $ZipPath))
    }
}
