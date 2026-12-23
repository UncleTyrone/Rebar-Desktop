# lib/ReleaseNotes.ps1: Release Notes timeline parser, bundled + GitHub UncleTyrone/Rebar-Desktop
# reader, and outdated-version banner check (ported from AmericasLauncher ReleaseNotes & LauncherAge).
# Pure PowerShell 5.1, ASCII only.

function Test-RebarVersionVeryOld([string]$Current, [string]$Latest) {
    # True when latest is a new major version or at least 2 minor versions ahead (LauncherAge.IsVeryOld).
    $cur = ConvertTo-RebarSemVer $Current
    $lat = ConvertTo-RebarSemVer $Latest
    if ($null -eq $cur -or $null -eq $lat) { return $false }
    if ($lat.Major -gt $cur.Major) { return $true }
    if ($lat.Major -eq $cur.Major -and ($lat.Minor - $cur.Minor) -ge 2) { return $true }
    $false
}

function Resolve-ReleaseItemKind([string]$Heading, [string]$Text) {
    $h = ([string]$Heading).ToLowerInvariant()
    if ($Text -match '^(?<area>[^:]{2,32}):\s*(?<kind>New|Security|Improved|Updated|Changed|Refactored|Fixed|Removed):\s*(?<body>.+)$') {
        return [pscustomobject]@{ Kind = $Matches['kind']; Area = $Matches['area'].Trim(); Text = $Matches['body'].Trim() }
    }
    $kind = if ($h -match 'security') { "Security" }
        elseif ($h -match 'fix|bug') { "Fixed" }
        elseif ($h -match 'improv|perf') { "Improved" }
        elseif ($h -match 'updat|upgrade|bump') { "Updated" }
        elseif ($h -match 'chang|break') { "Changed" }
        elseif ($h -match 'remov|drop|deprecat') { "Removed" }
        elseif ($h -match 'refactor|clean') { "Refactored" }
        else { "New" }
    $area = ($Heading -replace '^[^A-Za-z0-9]+', '').Trim()
    if ($area -eq "") { $area = "General" }
    [pscustomobject]@{ Kind = $kind; Area = $area; Text = $Text.Trim() }
}

function Test-ReleaseNoteSkipLine([string]$Line) {
    # Image markdown, HTML images, and bare image URLs are for the GitHub page. The launcher shows text.
    if ($Line -match '^!\[[^\]]*\]\([^)]+\)\s*$') { return $true }
    if ($Line -match '^<img\b') { return $true }
    if ($Line -match '^<p\b[^>]*>\s*<img\b') { return $true }
    if ($Line -match '^https?://\S+\.(png|jpe?g|gif|webp)(\?\S*)?$') { return $true }
    $false
}

function ConvertTo-ReleaseNotePlain([string]$Text) {
    $t = [string]$Text
    $t = [regex]::Replace($t, '!\[([^\]]*)\]\([^)]+\)', '$1')
    $t = [regex]::Replace($t, '\[([^\]]+)\]\([^)]+\)', '$1')
    $t = $t -replace '\*\*', '' -replace '__', '' -replace '`', ''
    $t.Trim()
}

function ConvertFrom-ReleaseNoteMarkdown([string]$Version, [string]$Markdown, [string]$PublishedAt = "", [bool]$IsAvailable = $false) {
    $items = New-Object System.Collections.Generic.List[object]
    $heading = "Highlights"
    $summary = ""
    foreach ($raw in @(([string]$Markdown) -split "`r?`n")) {
        $line = $raw.Trim()
        if ($line -eq "") { continue }
        if (Test-ReleaseNoteSkipLine $line) { continue }
        if ($line -match '^#{1,3}\s+(.+)$') {
            $h = $Matches[1].Trim()
            if ($h -notmatch '^v?\d+\.\d+' -and $h -notmatch '^Rebar') { $heading = $h }
            continue
        }
        if ($line -match '^[-*]\s+(.+)$') {
            $parsed = Resolve-ReleaseItemKind $heading (ConvertTo-ReleaseNotePlain $Matches[1])
            $items.Add($parsed)
        } elseif ($summary -eq "" -and -not $line.StartsWith("#")) {
            $plain = ConvertTo-ReleaseNotePlain $line
            if ($plain -ne "") { $summary = $plain }
        }
    }
    $sv = ConvertTo-RebarSemVer $Version
    $series = if ($null -ne $sv) { "v$($sv.Major).$($sv.Minor)" } else { "Other" }
    [pscustomobject]@{
        Version     = $Version
        Series      = $series
        PublishedAt = $PublishedAt
        Summary     = $summary
        IsAvailable = $IsAvailable
        Items       = $items.ToArray()
        Raw         = $Markdown
    }
}

function Get-BundledReleaseNotes([string]$AppRoot) {
    $dir = [IO.Path]::Combine($AppRoot, "relnotes")
    $list = New-Object System.Collections.Generic.List[object]
    if (-not [IO.Directory]::Exists($dir)) { return @() }
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter "*.md" -File -ErrorAction SilentlyContinue)) {
        try {
            $ver = [IO.Path]::GetFileNameWithoutExtension($f.Name)
            $md = [IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::UTF8)
            $list.Add((ConvertFrom-ReleaseNoteMarkdown $ver $md))
        } catch { }
    }
    @($list | Sort-Object -Property {
        $sv = ConvertTo-RebarSemVer ([string]$_.Version)
        if ($null -ne $sv) { ($sv.Major * 1000000) + ($sv.Minor * 1000) + $sv.Patch } else { 0 }
    } -Descending)
}

function Merge-ReleaseNotes($Bundled, $RemoteReleases, [string]$CurrentVersion = "") {
    # Notes packed with this build stay on What's New. A GitHub release body can be a short
    # overview with pictures; it fills in only a version this build does not already ship.
    $byVer = [ordered]@{}
    $curSv = ConvertTo-RebarSemVer $CurrentVersion
    foreach ($b in @($Bundled)) {
        if ($null -eq $b) { continue }
        $byVer[[string]$b.Version] = $b
    }
    foreach ($r in @($RemoteReleases)) {
        if ($null -eq $r) { continue }
        $tag = [string]$r.tag_name
        if (-not (Test-RebarReleaseTag $tag)) { continue }
        $ver = "v" + (ConvertFrom-RebarReleaseTag $tag)
        if ($byVer.Contains($ver)) { continue }
        $rSv = ConvertTo-RebarSemVer $ver
        $avail = ($null -ne $curSv -and $null -ne $rSv -and (Compare-RebarSemVer $rSv $curSv) -gt 0)
        $pub = if ($null -ne $r.PSObject.Properties["published_at"]) { ([string]$r.published_at).Substring(0, [Math]::Min(10, ([string]$r.published_at).Length)) } else { "" }
        $byVer[$ver] = ConvertFrom-ReleaseNoteMarkdown $ver ([string]$r.body) $pub $avail
    }
    @($byVer.Values | Sort-Object -Property {
        $sv = ConvertTo-RebarSemVer ([string]$_.Version)
        if ($null -ne $sv) { ($sv.Major * 1000000) + ($sv.Minor * 1000) + $sv.Patch } else { 0 }
    } -Descending)
}

function Get-RebarUpdateNotesText($Info, [string]$AppRoot = "") {
    # Settings > Updates shows one plain summary. Prefer the notes packed with this build.
    $latest = ""
    if ($null -ne $Info -and $null -ne $Info.PSObject.Properties["LatestVersion"]) {
        $latest = ([string]$Info.LatestVersion).Trim()
    }
    if ($latest -ne "" -and $AppRoot -ne "") {
        $name = if ($latest.StartsWith("v")) { $latest } else { "v$latest" }
        $path = [IO.Path]::Combine($AppRoot, "relnotes", "$name.md")
        if ([IO.File]::Exists($path)) {
            try {
                $md = [IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
                $packed = ConvertFrom-ReleaseNoteMarkdown $name $md
                if ([string]$packed.Summary -ne "") { return [string]$packed.Summary }
            } catch { }
        }
    }
    if ($null -eq $Info) { return "" }
    $ver = if ($latest -ne "") { $latest } else { "0.0.0" }
    $remote = ConvertFrom-ReleaseNoteMarkdown $ver ([string]$Info.Notes)
    if ([string]$remote.Summary -ne "") { return [string]$remote.Summary }
    ""
}

function Get-ReleaseNoteKindOrder([string]$Kind) {
    switch -Regex ([string]$Kind) {
        '^New$' { 0 }
        '^Improved$' { 1 }
        '^Updated$' { 2 }
        '^Changed$' { 3 }
        '^Refactored$' { 4 }
        '^Fixed$' { 5 }
        '^Removed$' { 6 }
        '^Security$' { 7 }
        default { 8 }
    }
}

function Sort-ReleaseNoteItems($Items) {
    # Keep each kind together. Inside a kind, keep the order the notes were written.
    $seq = 0
    $rows = foreach ($item in @($Items)) {
        if ($null -eq $item) { continue }
        $seq++
        [pscustomobject]@{ Ord = (Get-ReleaseNoteKindOrder ([string]$item.Kind)); Seq = $seq; Item = $item }
    }
    @($rows | Sort-Object Ord, Seq | ForEach-Object { $_.Item })
}

function Get-FilteredReleaseItems($Note, [string]$Kind = "All") {
    if ($null -eq $Note) { return @() }
    $items = if ($Kind -eq "" -or $Kind -eq "All") { @($Note.Items) } else { @($Note.Items | Where-Object { [string]$_.Kind -ieq $Kind }) }
    @(Sort-ReleaseNoteItems $items)
}
