# lib/Core.ps1: JSON I/O, folder helpers, switch rows, bug-report zip and tool capture (the settings model is in Settings.ps1).
# Functions only; Rebar.ps1 dot-sources this file. Nothing here touches the UI, the firewall
# or the registry.

function Get-GameExeName { "game_scarlett_master.exe" }

function Get-BuildExeNames { @("rebar.exe") }

# ---------------------------------------------------------------- JSON I/O

function Read-JsonFile([string]$Path) {
    # The parsed file; throws when it is missing or not JSON (callers decide what that means).
    $text = [IO.File]::ReadAllText($Path)
    if ($text.Trim() -eq "") { throw "$Path is empty" }
    $text | ConvertFrom-Json
}

function Write-JsonFile($Value, [string]$Path) {
    # Writes through a temp file beside the target and swaps it in, so a crash mid-write never
    # leaves half a settings file. .NET file calls take the path literally ([ and ] are fine).
    # [NullString]::Value: a plain $null reaches .NET as "", which Replace takes as a bad path.
    $json = $Value | ConvertTo-Json -Depth 8
    $tmp = "$Path.tmp-$PID"
    [IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding $false))
    try {
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($tmp, $Path, [NullString]::Value) } else { [IO.File]::Move($tmp, $Path) }
    } finally {
        if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) }
    }
}

# ---------------------------------------------------------------- folders

function Get-FolderKeys {
    # Every key of rebar-folders.json, in file order.
    @("Root", "GameDir", "SourceDir", "FidelityFxDir", "DataDir", "CacheDir")
}

function Format-FolderPath([string]$Path) {
    # Trimmed, without quotes or a trailing backslash (a bare drive root keeps its one).
    $clean = ([string]$Path).Trim().Trim('"').Trim()
    if ($clean.Length -gt 3) { $clean = $clean.TrimEnd("\") }
    $clean
}

function Test-FullFolderPath([string]$Path) {
    # A full path on a drive letter, without characters Windows forbids in a path (control
    # characters among them: [IO.Path]::Combine throws on a tab, so one saved would stop every start).
    $Path -match '^[A-Za-z]:\\[^<>"|?*\x00-\x1F]*$' -and -not $Path.Substring(2).Contains(":")
}

function Save-RebarFolders($Folders, [string]$Path) {
    $out = [ordered]@{}
    foreach ($key in Get-FolderKeys) { $out[$key] = [string]$Folders[$key] }
    Write-JsonFile $out $Path
    # The runtime folder's own record of the game folder (what larp's 1-Select-Game-Folder.bat
    # writes), so the .bat launchers and this launcher agree. Only when the folder is there.
    if ([IO.Directory]::Exists([string]$Folders.Root) -and [string]$Folders.GameDir -ne "") {
        try { [IO.File]::WriteAllText([IO.Path]::Combine([string]$Folders.Root, "game-dir.txt"), [string]$Folders.GameDir + "`r`n") } catch { }
    }
}

# ---------------------------------------------------------------- switches


# ---------------------------------------------------------------- settings backup

function Backup-SettingsFile([string]$Path) {
    # Copies the file to <name>.bak-yyyyMMdd-HHmmss beside it; the new path, "" when there is
    # nothing to copy or it could not be.
    if (-not [IO.File]::Exists($Path)) { return "" }
    $to = "$Path.bak-" + (Get-Date).ToString("yyyyMMdd-HHmmss")
    try { [IO.File]::Copy($Path, $to, $true); $to } catch { "" }
}

function New-SwitchRow([string]$Name, [string]$Value) {
    [pscustomobject]@{ Name = $Name; Value = $Value }
}

function ConvertTo-SwitchRows($Table) {
    @($Table.Keys | ForEach-Object { New-SwitchRow $_ $Table[$_] })
}

function Get-DefaultLockFiles {
    # Start with no machine locks configured; players can add their own lock files in Settings.
    [string[]]@()
}

function Get-MaxLockFiles { 20 }

# ---------------------------------------------------------------- switch grid filter

function Get-CatalogProp($Obj, [string]$Name, $Default = $null) {
    # StrictMode-safe property read: ConvertFrom-Json omits serde skip_serializing_if fields.
    if ($null -eq $Obj) { return $Default }
    $p = $Obj.PSObject.Properties[$Name]
    if ($null -eq $p) { return $Default }
    $p.Value
}

function Get-FilteredSwitchRows($Settings, [string]$Filter = "", [string]$Tier = "all") {
    # Switch rows that match an optional name filter and catalog tier (all = no tier filter).
    $filter = ([string]$Filter).Trim()
    $tier = ([string]$Tier).Trim().ToLowerInvariant()
    if ($tier -eq "") { $tier = "all" }
    $like = if ($filter -ne "") { "*" + [WildcardPattern]::Escape($filter) + "*" } else { "" }
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($s in @($Settings.Switches)) {
        $name = ([string]$s.Name).Trim()
        if ($name -eq "" -and ([string]$s.Value).Trim() -eq "") { continue }
        if ($like -ne "" -and $name -notlike $like) { continue }
        if ($tier -ne "all") {
            $info = Get-StemInfo $name
            $stemTier = if ($null -ne $info) { [string](Get-CatalogProp $info "tier" "other") } else { "other" }
            if ($stemTier -cne $tier) { continue }
        }
        $rows.Add($s)
    }
    $rows.ToArray()
}

function Get-SwitchGridRowFilter([object[]]$MatchedRows, [string]$Filter = "", [string]$Tier = "all") {
    # DataView.RowFilter for the switch grid. Empty string = show every row.
    $filter = ([string]$Filter).Trim()
    $tier = ([string]$Tier).Trim().ToLowerInvariant()
    if ($tier -eq "") { $tier = "all" }
    if ($filter -eq "" -and $tier -eq "all") { return "" }
    if ($null -eq $MatchedRows -or $MatchedRows.Count -eq 0) { return "1=0" }
    (@($MatchedRows) | ForEach-Object {
        $n = ([string]$_.Name).Replace("'", "''")
        "Name='$n'"
    }) -join " OR "
}

function Import-SettingsTxt([string]$Path) {
    # Parse REBAR_NAME=VALUE lines (and optional --set NAME=VALUE) from a rebar-settings.txt.
    if (-not [IO.File]::Exists($Path)) { throw "File not found: $Path" }
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($line in [IO.File]::ReadAllLines($Path)) {
        $t = $line.Trim()
        if ($t -eq "" -or $t.StartsWith("#") -or $t.StartsWith(";")) { continue }
        if ($t -match '^--set\s+(.+)$') { $t = $Matches[1].Trim() }
        if ($t -match '^(REBAR_[A-Z0-9_]+)\s*=\s*(.*)$') {
            $rows.Add((New-SwitchRow $Matches[1] $Matches[2].Trim()))
        }
    }
    $rows.ToArray()
}

function New-BugReportZip {
    # Paths-only bug zip: selected run's game.log (+ game.out/result.json if present), crashes.log,
    # crash.log under data - no game assets. Returns ZipPath.
    param(
        [string]$RunDir = "",
        [Parameter(Mandatory = $true)]$Folders,
        [string]$DestinationDir = ""
    )
    if ($DestinationDir -eq "") { $DestinationDir = [Environment]::GetFolderPath("Desktop") }
    $stamp = (Get-Date).ToString("yyyyMMdd-HHmmss")
    $zipPath = [IO.Path]::Combine($DestinationDir, "rebar-bug-$stamp.zip")
    $stage = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-bug-$stamp-$PID")
    [void][IO.Directory]::CreateDirectory($stage)
    try {
        $copied = 0
        if ($RunDir -ne "" -and [IO.Directory]::Exists($RunDir)) {
            foreach ($name in @("game.log", "game.out", "result.json", "env.txt", "evidence-errors.txt")) {
                $src = [IO.Path]::Combine($RunDir, $name)
                if ([IO.File]::Exists($src)) {
                    [IO.File]::Copy($src, [IO.Path]::Combine($stage, $name), $true)
                    $copied++
                }
            }
        }
        $data = [string]$Folders.DataDir
        if ($data -ne "") {
            foreach ($name in @("crashes.log", "crash.log")) {
                $src = [IO.Path]::Combine($data, $name)
                if ([IO.File]::Exists($src)) {
                    [IO.File]::Copy($src, [IO.Path]::Combine($stage, $name), $true)
                    $copied++
                }
            }
        }
        $list = [IO.Path]::Combine($stage, "PATHS.txt")
        @(
            "Rebar bug zip (paths / logs only - no game assets)"
            "created=$stamp"
            "run=$RunDir"
            "data=$data"
            "files=$copied"
        ) | Set-Content -LiteralPath $list -Encoding UTF8
        if ([IO.File]::Exists($zipPath)) { Remove-Item -LiteralPath $zipPath -Force }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::CreateFromDirectory($stage, $zipPath)
        $zipPath
    } finally {
        try { if ([IO.Directory]::Exists($stage)) { Remove-Item -LiteralPath $stage -Recurse -Force } } catch { }
    }
}

function Get-ToolCommandLine([string]$Exe, [string]$Command, [string]$ExtraArgs = "") {
    $parts = New-Object System.Collections.Generic.List[string]
    [void]$parts.Add((Format-PlayArg $Exe))
    [void]$parts.Add($Command)
    $extra = ([string]$ExtraArgs).Trim()
    if ($extra -ne "") { [void]$parts.Add($extra) }
    ($parts -join " ")
}

function Wait-RebarProcess($Process, [int]$TimeoutMs) {
    # Wait for a child without freezing the WPF window: pump the dispatcher while it runs.
    # Returns $true when the process exited, $false on timeout.
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $disp = $null
    try { $disp = [System.Windows.Threading.Dispatcher]::FromThread([Threading.Thread]::CurrentThread) } catch { }
    while (-not $Process.HasExited) {
        if ($sw.ElapsedMilliseconds -ge $TimeoutMs) { return $false }
        if ($null -ne $disp) {
            try { $disp.Invoke([Action] {}, [System.Windows.Threading.DispatcherPriority]::Background) } catch { }
        }
        Start-Sleep -Milliseconds 15
    }
    $true
}

function Invoke-RebarToolCapture([string]$Exe, [string]$Command, [string]$ExtraArgs = "", [int]$TimeoutMs = 120000, $Environment = $null, [string]$WorkingDir = "") {
    # Run one rebar tool command and capture stdout/stderr + exit code (no new console window).
    # $Environment (name -> value) is set for the child (the game folders, so `config` shows them);
    # $WorkingDir is its folder (default: the exe's).
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $args = $Command
    if (([string]$ExtraArgs).Trim() -ne "") { $args = "$Command $(([string]$ExtraArgs).Trim())" }
    $psi.Arguments = $args
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.WorkingDirectory = [IO.Path]::GetDirectoryName($Exe)
    if ($WorkingDir -ne "" -and [IO.Directory]::Exists($WorkingDir)) { $psi.WorkingDirectory = $WorkingDir }
    if ($null -ne $Environment) {
        foreach ($k in @($psi.EnvironmentVariables.Keys)) { if ([string]$k -like "REBAR_*") { $psi.EnvironmentVariables.Remove($k) } }
        foreach ($k in @($Environment.Keys)) { $psi.EnvironmentVariables[[string]$k] = [string]$Environment[$k] }
    }
    $p = [Diagnostics.Process]::Start($psi)
    # Read both pipes asynchronously so a full stderr buffer cannot deadlock the wait, and
    # keep the window responsive until the child exits.
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    $timedOut = -not (Wait-RebarProcess $p $TimeoutMs)
    if ($timedOut) {
        try { $p.Kill() } catch { }
        try { [void]$p.WaitForExit(2000) } catch { }
    }
    $out = ""
    $err = ""
    try { $out = [string]$outTask.Result } catch { }
    try { $err = [string]$errTask.Result } catch { }
    if ($timedOut) {
        return [pscustomobject]@{ ExitCode = -1; StdOut = $out; StdErr = $err; TimedOut = $true; Argv = (Get-ToolCommandLine $Exe $Command $ExtraArgs) }
    }
    [pscustomobject]@{ ExitCode = $p.ExitCode; StdOut = $out; StdErr = $err; TimedOut = $false; Argv = (Get-ToolCommandLine $Exe $Command $ExtraArgs) }
}
