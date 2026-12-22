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

function ConvertFrom-ReleaseNoteMarkdown([string]$Version, [string]$Markdown, [string]$PublishedAt = "", [bool]$IsAvailable = $false) {
    $items = New-Object System.Collections.Generic.List[object]
    $heading = "Highlights"
    $summary = ""
    foreach ($raw in @(([string]$Markdown) -split "`r?`n")) {
        $line = $raw.Trim()
        if ($line -eq "") { continue }
        if ($line -match '^#{1,3}\s+(.+)$') {
            $h = $Matches[1].Trim()
            if ($h -notmatch '^v?\d+\.\d+' -and $h -notmatch '^Rebar') { $heading = $h }
            continue
        }
        if ($line -match '^[-*]\s+(.+)$') {
            $parsed = Resolve-ReleaseItemKind $heading $Matches[1].Trim()
            $items.Add($parsed)
        } elseif ($summary -eq "" -and -not $line.StartsWith("#")) {
            $summary = $line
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
    $byVer = [ordered]@{}
    $curSv = ConvertTo-RebarSemVer $CurrentVersion
    foreach ($r in @($RemoteReleases)) {
        if ($null -eq $r) { continue }
        $tag = [string]$r.tag_name
        if (-not (Test-RebarReleaseTag $tag)) { continue }
        $ver = "v" + (ConvertFrom-RebarReleaseTag $tag)
        $rSv = ConvertTo-RebarSemVer $ver
        $avail = ($null -ne $curSv -and $null -ne $rSv -and (Compare-RebarSemVer $rSv $curSv) -gt 0)
        $pub = if ($null -ne $r.PSObject.Properties["published_at"]) { ([string]$r.published_at).Substring(0, [Math]::Min(10, ([string]$r.published_at).Length)) } else { "" }
        $byVer[$ver] = ConvertFrom-ReleaseNoteMarkdown $ver ([string]$r.body) $pub $avail
    }
    foreach ($b in @($Bundled)) {
        if ($null -eq $b) { continue }
        if (-not $byVer.Contains([string]$b.Version)) { $byVer[[string]$b.Version] = $b }
    }
    @($byVer.Values | Sort-Object -Property {
        $sv = ConvertTo-RebarSemVer ([string]$_.Version)
        if ($null -ne $sv) { ($sv.Major * 1000000) + ($sv.Minor * 1000) + $sv.Patch } else { 0 }
    } -Descending)
}

function Get-FilteredReleaseItems($Note, [string]$Kind = "All") {
    if ($null -eq $Note) { return @() }
    if ($Kind -eq "" -or $Kind -eq "All") { return @($Note.Items) }
    @($Note.Items | Where-Object { [string]$_.Kind -ieq $Kind })
}
