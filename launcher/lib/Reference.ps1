# lib/Reference.ps1: what larp itself recommends, read live from the files that ship with it.
#
# The launcher keeps no table of switches or values. At start it parses:
#   * the profile batch files (docs\launchers\*.bat in the repository): every `set "REBAR_X=value"` line is that
#     profile's recommended environment, and the `... rebar.exe run <game exe> ... ` line gives the
#     profile's exact command line arguments. A profile is any batch file with such a run line, so
#     a new or changed .bat shows up after the next sync with no launcher edit.
#   * environment-variables.md (docs\): the catalog of switches (name, values, default, description,
#     grouped by the document's own section headings) and the CLI command table.
#   * a helper batch file with `nv-profile --mb` (the shader heap choices).
# They are looked for in <launcher>\reference\ (the payload the build embeds, all files flat) and, for
# development and the self-test, in ..\docs\launchers and ..\docs (the repository layout). A line of a batch file that is not
# understood is kept in Profile.Unrecognised, and the UI shows it as a warning; nothing is dropped
# silently. Functions only; ASCII only.

function Get-LauncherDir { Split-Path -Parent $PSScriptRoot }

function Get-ReferenceDirs([string]$AppRoot = "") {
    # The folders the reference files are read from, in order: <AppRoot>\reference (the embedded
    # payload) when it holds the environment document or a batch file, else the repository's
    # ..\docs\launchers and ..\docs (those that exist and hold one). Empty when none.
    # REBAR_LAUNCHER_REFERENCE (a folder) overrides the search: for trying a changed recommendation.
    $over = [string]$env:REBAR_LAUNCHER_REFERENCE
    if ($over -ne "" -and [IO.Directory]::Exists($over)) { return @($over) }
    if ($AppRoot -eq "") { $AppRoot = Get-LauncherDir }
    $has = {
        param($d)
        [IO.Directory]::Exists($d) -and @(Get-ChildItem -LiteralPath $d -File -Include "environment-variables.md", "*.bat" -ErrorAction SilentlyContinue).Count -gt 0
    }
    $payload = [IO.Path]::Combine($AppRoot, "reference")
    if (& $has $payload) { return @($payload) }
    $found = New-Object System.Collections.Generic.List[string]
    foreach ($cand in @([IO.Path]::GetFullPath([IO.Path]::Combine($AppRoot, "..\docs\launchers")), [IO.Path]::GetFullPath([IO.Path]::Combine($AppRoot, "..\docs")))) {
        if (& $has $cand) { $found.Add($cand) }
    }
    $found.ToArray()
}

function Get-ReferenceDir([string]$AppRoot = "") {
    # The first of Get-ReferenceDirs, "" when there is none.
    $d = @(Get-ReferenceDirs $AppRoot)
    if ($d.Count -gt 0) { return [string]$d[0] }
    ""
}

# ---------------------------------------------------------------- the environment document

function Split-MdRow([string]$Line) {
    # The cells of a markdown table row; "\|" inside a cell is a bar, not a separator.
    $t = $Line.Trim()
    if ($t.StartsWith("|")) { $t = $t.Substring(1) }
    if ($t.EndsWith("|") -and -not $t.EndsWith("\|")) { $t = $t.Substring(0, $t.Length - 1) }
    $cells = New-Object System.Collections.Generic.List[string]
    $sb = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt $t.Length; $i++) {
        $c = $t[$i]
        if ($c -eq "\" -and $i + 1 -lt $t.Length -and $t[$i + 1] -eq "|") { [void]$sb.Append("|"); $i++; continue }
        if ($c -eq "|") { $cells.Add($sb.ToString().Trim()); [void]$sb.Clear(); continue }
        [void]$sb.Append($c)
    }
    $cells.Add($sb.ToString().Trim())
    $cells.ToArray()
}

function Get-CodeSpans([string]$Text) {
    @([regex]::Matches($Text, '`([^`]+)`') | ForEach-Object { $_.Groups[1].Value })
}

function Get-ChoiceTokens([string]$ValuesCell) {
    # The literal choices a "Values" cell names: its code spans, minus placeholders (<path>,
    # <1..32>, float) and the two ends of a written range (`-2.0` .. `+2.0`). Order kept.
    # A range of whole numbers with the same unit (`2x`..`6x`) is a list of choices, not a span
    # of numbers: it becomes each step (2x, 3x, 4x, 5x, 6x).
    $text = [regex]::Replace($ValuesCell, '`(\d+)([A-Za-z]+)`\s*\.\.\s*`(\d+)([A-Za-z]+)`', {
            param($m)
            $lo = [int]$m.Groups[1].Value; $hi = [int]$m.Groups[3].Value; $unit = $m.Groups[2].Value
            if ($unit -cne $m.Groups[4].Value -or $hi -le $lo -or ($hi - $lo) -gt 16) { return $m.Value }
            (@($lo..$hi | ForEach-Object { '`' + $_ + $unit + '`' }) -join ", ")
        })
    $text = [regex]::Replace($text, '`[^`]+`\s*\.\.\s*`[^`]+`', "")
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($tok in @(Get-CodeSpans $text)) {
        $v = $tok.Trim()
        if ($v -eq "" -or $v -match '[<>]' -or $v -match '^float' -or $v -match '\.\.') { continue }
        if (-not $out.Contains($v)) { $out.Add($v) }
    }
    $out.ToArray()
}

function Get-SectionId([string]$Title) {
    $id = ($Title.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim("-")
    if ($id -eq "") { $id = "other" }
    $id
}

function Read-EnvCatalog([string]$Path) {
    # Parses docs\environment-variables.md. Returns Sections (id, title), Rows (one per REBAR_*
    # variable) , Commands (the CLI table) and CliFlags (the optional flags of `run`).
    $sections = New-Object System.Collections.Generic.List[object]
    $rows = New-Object System.Collections.Generic.List[object]
    $commands = New-Object System.Collections.Generic.List[object]
    $flags = New-Object System.Collections.Generic.List[object]
    if ($Path -eq "" -or -not [IO.File]::Exists($Path)) {
        return [pscustomobject]@{ Path = $Path; Sections = @(); Rows = @(); Commands = @(); CliFlags = @() }
    }
    $mode = ""
    $section = $null
    foreach ($line in [IO.File]::ReadAllLines($Path, [Text.Encoding]::UTF8)) {
        if ($line -match '^##\s+\d*\.?\s*(.+)$' -and $line -notmatch '^###') {
            $heading = $Matches[1].Trim()
            if ($heading -match 'CLI|Subcommand') { $mode = "cli" } elseif ($heading -match 'Environment') { $mode = "env" } else { $mode = "" }
            $section = $null
            continue
        }
        if ($line -match '^###\s+(.+)$') {
            $title = $Matches[1].Trim()
            $section = [pscustomobject]@{ id = (Get-SectionId $title); title = $title }
            $sections.Add($section)
            continue
        }
        if (-not $line.TrimStart().StartsWith("|")) { continue }
        $cells = @(Split-MdRow $line)
        if ($cells.Count -lt 2) { continue }
        if ($mode -eq "cli") {
            $spans = @(Get-CodeSpans $cells[0])
            if ($spans.Count -eq 0 -or -not $spans[0].StartsWith("rebar.exe")) { continue }
            $cmd = $spans[0].Substring("rebar.exe".Length).Trim()
            # Alternative values written as extra code spans: "`... --mb 2048` *(or `1024`)*".
            $alts = @($spans | Select-Object -Skip 1 | Where-Object { -not $_.StartsWith("rebar.exe") -and $_ -notmatch '\s' })
            $commands.Add([pscustomobject]@{ command = $cmd; description = $cells[1]; alternatives = $alts; needsAdmin = ($cells[1] -match 'Administrator') })
            if ($cmd -match '^run\b') {
                foreach ($m in [regex]::Matches($cmd, '\[(--[a-z][a-z0-9-]*)(?:\s+([^\]]+))?\]')) {
                    $spec = $m.Groups[2].Value.Trim()
                    $choices = @()
                    if ($spec -ne "" -and $spec -notmatch '[<>]') { $choices = @($spec -split '\|' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" }) }
                    $flags.Add([pscustomobject]@{ name = $m.Groups[1].Value; spec = $spec; choices = $choices; takesValue = ($spec -ne "") })
                }
            }
            continue
        }
        if ($mode -ne "env") { continue }
        $nameSpans = @(Get-CodeSpans $cells[0])
        if ($nameSpans.Count -eq 0 -or $nameSpans[0] -notmatch '^REBAR_[A-Z0-9_]+$') { continue }
        $valuesCell = ""; $default = ""; $desc = ""
        if ($cells.Count -ge 2) { $valuesCell = $cells[1] }
        if ($cells.Count -ge 3) { $default = $cells[2] }
        if ($cells.Count -ge 4) { $desc = ($cells[3..($cells.Count - 1)] -join " | ") }
        $sid = "other"; $stitle = "Other"
        if ($null -ne $section) { $sid = $section.id; $stitle = $section.title }
        $rows.Add([pscustomobject]@{
            key = $nameSpans[0]; section = $sid; sectionTitle = $stitle; valuesText = $valuesCell; default = $default
            about = $desc; choices = @(Get-ChoiceTokens $valuesCell)
        })
    }
    [pscustomobject]@{ Path = $Path; Sections = $sections.ToArray(); Rows = $rows.ToArray(); Commands = $commands.ToArray(); CliFlags = $flags.ToArray() }
}

# ---------------------------------------------------------------- the profile batch files

function Get-BatOwnedNames {
    # Batch variables that only compute paths the launcher sets from its own folders.
    @("REBAR_ROOT", "REBAR_GAME_DIR", "REBAR_GAME_EXE", "REBAR_CACHE_DIR", "REBAR_DATA_DIR", "REBAR_OLD_CP", "REBAR_ANSI_CP")
}

function Split-ArgText([string]$Text) {
    # Whitespace-separated tokens, double quotes group; quotes are kept on the token.
    @([regex]::Matches($Text, '"[^"]*"|\S+') | ForEach-Object { $_.Value })
}

function Read-ProfileBat([string]$Path) {
    # Parses one batch file. Returns $null when it has no `rebar.exe ... run` line (a helper, not a profile).
    $lines = [IO.File]::ReadAllLines($Path)
    $title = ""
    $envMap = [ordered]@{}
    $runArgs = $null
    $unrec = New-Object System.Collections.Generic.List[string]
    $depth = 0
    $n = 0
    foreach ($raw in $lines) {
        $n++
        $t = $raw.Trim()
        $inBlock = $depth -gt 0
        # block bookkeeping first: "if ... (" opens, ")" closes, ") else (" does both
        $opens = $t.EndsWith("(")
        $closes = $t.StartsWith(")")
        if ($t -eq "") { continue }
        if ($closes) { $depth = [Math]::Max(0, $depth - 1) }
        if ($opens) { $depth++ }
        if ($closes -and ($t -eq ")" -or $t -match '^\)\s*else\s*\($')) { continue }
        if ($t -match '^(@echo\s+off|setlocal\b|endlocal\b|pause\b|popd\b|exit\b|echo\b|echo\.|rem\b|::|goto\b|:\w+)') { continue }
        if ($opens -and $t -match '^(if\b|\)\s*else)') { continue }
        if ($t -match '^title\s+(.+)$') { $title = $Matches[1].Trim(); continue }
        if ($t -match '^(?i)(pushd|mkdir|md|chcp)\b') { continue }
        if ($t -match '^(?i)for\s+/f\b.*\(''chcp''\)' -or $t -match '^(?i)if\s+defined\s+REBAR_(OLD|ANSI)_CP\s+chcp\b') { continue }   # the code-page switch around reading game-dir.txt
        if ($t -match '^(?i)for\s+/f\b.*reg\s+query\s+"HKLM\\SYSTEM\\CurrentControlSet\\Control\\Nls\\CodePage"') { continue }   # the system code page, for a hand-made game-dir.txt   # the code-page switch around reading game-dir.txt
        if ($t -match '^(?i)net\s+session\b' -or $t -match '^(?i)choice\b') { continue }
        # a rebar.exe command line
        if ($t -match '(?i)rebar\.exe[''"]?\)?\s+run\s+(?<rest>.+)$') {
            $rest = $Matches["rest"]
            $cut = [regex]::Match($rest, '\s2>&1|\s\||\s>|;\s*exit|"\s*$')
            if ($cut.Success) { $rest = $rest.Substring(0, $cut.Index) }
            $tokens = @(Split-ArgText $rest)
            if ($tokens.Count -eq 0) { $unrec.Add("line ${n}: $t"); continue }
            $first = $tokens[0].Trim('"')
            if ($first -notmatch '^(\$env:REBAR_GAME_EXE|%REBAR_GAME_EXE%)$') {
                $unrec.Add("line ${n}: the game executable is not REBAR_GAME_EXE in: $t")
            }
            $runArgs = @($tokens | Select-Object -Skip 1 | ForEach-Object { $_.Trim('"') })
            continue
        }
        if ($t -match '(?i)rebar\.exe') {
            if ($t -match '(?i)nv-profile|zip-logs|config') { continue }   # helper commands, not a run
            $unrec.Add("line ${n}: $t"); continue
        }
        # set statements
        if ($t -match '^(?i)(?:if\s.+?\s)?set\s+(?<flag>/[pa]\s+)?"?(?<name>[A-Za-z0-9_]+)=(?<value>.*?)"?\s*$' -or $t -match '^(?i)(?:if\s.+?\s)?set\s+/p\s+"?(?<name>[A-Za-z0-9_]+)=') {
            $name = $Matches["name"]
            $value = if ($Matches.ContainsKey("value")) { [string]$Matches["value"] } else { "" }
            $flag = if ($Matches.ContainsKey("flag")) { [string]$Matches["flag"] } else { "" }
            if ((Get-BatOwnedNames) -contains $name) { continue }
            if ($name -notmatch '^REBAR_') {
                if ($value -match '^%ERRORLEVEL%$' -or $name -eq "HEAP_MB") { continue }   # plumbing
                $unrec.Add("line ${n}: sets a variable that is not REBAR_*: $t"); continue
            }
            if ($inBlock) { $unrec.Add("line ${n}: a conditional setting: $t"); continue }
            if ($flag.Trim() -ne "") { $unrec.Add("line ${n}: $($flag.Trim()) is not understood for $name : $t"); continue }
            $stripped = [regex]::Replace($value, '%REBAR_(ROOT|GAME_DIR)%', "")
            if ($stripped -match '%') { $unrec.Add("line ${n}: an unknown variable reference in: $t"); continue }
            $envMap[$name] = $value
            continue
        }
        if ($t -match '^(?i)if\b') {
            # a one-line condition around a known command
            if ($t -match '\b(?i:mkdir|md|pause|exit|echo|goto)\b') { continue }
            $unrec.Add("line ${n}: $t"); continue
        }
        if ($inBlock) { continue }
        $unrec.Add("line ${n}: $t")
    }
    if ($null -eq $runArgs -or $envMap.Contains("REBAR_SAFE_MODE")) { return $null }   # a recovery helper (it retries in Safe Mode), not a profile
    $id = [IO.Path]::GetFileNameWithoutExtension($Path)
    $label = $title -replace '^(?i)rebar\s*-\s*', ''
    if ($label -eq "") { $label = $id }
    $console = ""
    for ($i = 0; $i -lt $runArgs.Count - 1; $i++) { if ($runArgs[$i] -eq "--console") { $console = [string]$runArgs[$i + 1] } }
    [pscustomobject]@{ Id = $id; File = $Path; Label = $label; Env = $envMap; Args = $runArgs; Console = $console; Unrecognised = $unrec.ToArray() }
}

function Read-HeapChoices([string]$Path) {
    # The NVIDIA shader heap sizes a helper batch file offers (`set "HEAP_MB=1024"`), with the
    # text of its menu line ("[1] 2048 MiB - 12 GB+ VRAM ..."). Each: Mb, Text, MinVramGb (the
    # number the VRAM text starts with).
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($line in [IO.File]::ReadAllLines($Path)) {
        $m = [regex]::Match($line, '\[\d\]\s*(\d+)\s*MiB\s*-\s*(\d+)(?:-(\d+))?\s*GB(\+)?\s*VRAM\s*(?<rest>.*)$')
        if ($m.Success) {
            $out.Add([pscustomobject]@{ Mb = [int]$m.Groups[1].Value; Text = $line.Trim().Replace("echo", "").Trim(); MinVramGb = [int]$m.Groups[2].Value })
        }
    }
    $out.ToArray()
}

function Get-ProfileDefaultId($Profiles) {
    # Series X with keyboard and mouse when there is one, else the first.
    $list = @($Profiles)
    if ($list.Count -eq 0) { return "" }
    foreach ($p in $list) { if ($p.Console -eq "series-s" -and $p.Label -match '(?i)keyboard') { return [string]$p.Id } }
    [string]$list[0].Id
}

function Get-Reference([string]$AppRoot = "", [string]$Dir = "") {
    # The parsed reference: Dir, Catalog (Read-EnvCatalog), Profiles (ordered by file name),
    # HeapChoices, DefaultProfile, Warnings (profile lines not understood, files missing).
    # Cached until a file changes.
    $dirs = if ($Dir -ne "") { @($Dir) } else { @(Get-ReferenceDirs $AppRoot) }
    $Dir = $dirs -join "; "
    $files = @()
    foreach ($d in $dirs) {
        if ([IO.Directory]::Exists($d)) { $files += @(Get-ChildItem -LiteralPath $d -File -Include "*.bat", "environment-variables.md" -ErrorAction SilentlyContinue | Sort-Object FullName) }
    }
    $stamp = ($files | ForEach-Object { "$($_.FullName)|$($_.Length)|$($_.LastWriteTimeUtc.Ticks)" }) -join ";"
    $cached = Get-Variable -Name RebarReferenceCache -Scope Global -ValueOnly -ErrorAction SilentlyContinue
    if ($null -ne $cached -and $cached.Dir -eq $Dir -and $cached.Stamp -eq $stamp) { return $cached.Value }
    $warnings = New-Object System.Collections.Generic.List[string]
    $envDoc = @($files | Where-Object { $_.Name -eq "environment-variables.md" } | Select-Object -First 1)
    $catalog = if ($envDoc.Count -gt 0) { Read-EnvCatalog $envDoc[0].FullName } else { Read-EnvCatalog "" }
    if ($envDoc.Count -eq 0) { $warnings.Add("environment-variables.md was not found in '$Dir': the switch catalog is empty.") }
    $profiles = New-Object System.Collections.Generic.List[object]
    $heap = @()
    foreach ($f in @($files | Where-Object { $_.Extension -eq ".bat" } | Sort-Object Name)) {
        $p = $null
        try { $p = Read-ProfileBat $f.FullName } catch { $warnings.Add("$($f.Name) could not be read: $($_.Exception.Message)"); continue }
        if ($null -ne $p) {
            $profiles.Add($p)
            foreach ($u in $p.Unrecognised) { $warnings.Add("$($p.Label) ($($f.Name)) $u") }
        } else {
            $h = @(Read-HeapChoices $f.FullName)
            if ($h.Count -gt 0) { $heap = $h }
        }
    }
    if ($profiles.Count -eq 0) { $warnings.Add("No profile batch file (a .bat with a rebar.exe run line) was found in '$Dir'.") }
    if ($heap.Count -eq 0) {
        # Pure vodka uses flagless `rebar.exe nv-profile` (sets NVIDIA shader heap bit directly).
        $heap = @(
            [pscustomobject]@{ Mb = 2048; MinVramGb = 12; Text = "NVIDIA shader heap via rebar.exe nv-profile (recommended for cards with 12 GB VRAM or more)." },
            [pscustomobject]@{ Mb = 1024; MinVramGb = 8; Text = "NVIDIA shader heap via rebar.exe nv-profile (recommended for cards with 8 GB VRAM or more)." }
        )
    }
    $value = [pscustomobject]@{
        Dir = $Dir; Catalog = $catalog; Profiles = $profiles.ToArray(); HeapChoices = $heap
        DefaultProfile = (Get-ProfileDefaultId $profiles.ToArray()); Warnings = $warnings.ToArray()
    }
    Set-Variable -Name RebarReferenceCache -Scope Global -Value @{ Dir = $Dir; Stamp = $stamp; Value = $value }
    $value
}

function Get-ReferenceProfile($Reference, [string]$Id) {
    foreach ($p in @($Reference.Profiles)) { if ([string]$p.Id -ceq $Id) { return $p } }
    $null
}

function Resolve-BatValue([string]$Value, $Folders) {
    $v = $Value.Replace("%REBAR_ROOT%", [string]$Folders.Root).Replace("%REBAR_GAME_DIR%", [string]$Folders.GameDir)
    $v
}

function Get-ProfileEnvironment($Profile, $Folders) {
    # The profile's recommended environment with %REBAR_ROOT% and %REBAR_GAME_DIR% resolved against
    # the launcher's folders. A path switch (one that names a folder or file of the runtime layout)
    # is kept only when that path exists: the runtime finds its own folders beside rebar.exe.
    $out = [ordered]@{}
    if ($null -eq $Profile) { return $out }
    foreach ($k in @($Profile.Env.Keys)) {
        $raw = [string]$Profile.Env[$k]
        if ($raw -match '%REBAR_(ROOT|GAME_DIR)%') {
            $path = Resolve-BatValue $raw $Folders
            if (-not ([IO.File]::Exists($path) -or [IO.Directory]::Exists($path))) { continue }
            $out[$k] = $path
        } else {
            $out[$k] = $raw
        }
    }
    $out
}

function Get-ProfileConsole($Profile) { if ($null -eq $Profile) { "" } else { [string]$Profile.Console } }

function Get-ConsoleChoices($Reference) {
    # The console values the run command documents ([--console series-x|series-s]) plus the ones
    # the profiles use, in first-seen order.
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($f in @($Reference.Catalog.CliFlags)) { if ($f.name -eq "--console") { foreach ($c in @($f.choices)) { if (-not $out.Contains([string]$c)) { $out.Add([string]$c) } } } }
    foreach ($p in @($Reference.Profiles)) { if ($p.Console -ne "" -and -not $out.Contains([string]$p.Console)) { $out.Add([string]$p.Console) } }
    $out.ToArray()
}
