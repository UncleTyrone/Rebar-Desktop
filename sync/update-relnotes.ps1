# sync/update-relnotes.ps1: keep launcher What's New in step with the current Rebar version.
# Reads the upstream CHANGELOG, writes any missing launcher\relnotes\vX.Y.Z.md, and refuses
# to finish while the Cargo.toml version has no note. Existing notes are left alone so a
# hand-written page is not replaced. Then writes launcher\relnotes\CHANGELOG.txt, the plain
# changelog that build.ps1 copies into the package README. ASCII, Windows PowerShell 5.1.
[CmdletBinding()]
param(
    [string]$Repo = "",
    [string]$Changelog = "D:\GTA 6\sources\vodka\CHANGELOG.md",
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ($Repo -eq "") { $Repo = Split-Path -Parent $PSScriptRoot }
$notesDir = Join-Path $Repo "launcher\relnotes"
$cargo = Join-Path $Repo "apps\rebar\Cargo.toml"
if (-not (Test-Path -LiteralPath $cargo)) { throw "Cargo.toml not found: $cargo" }
if (-not (Test-Path -LiteralPath $Changelog)) { throw "Changelog not found: $Changelog" }
if (-not (Test-Path -LiteralPath $notesDir)) { [void][IO.Directory]::CreateDirectory($notesDir) }

function Get-CargoVersion([string]$Path) {
    $text = [IO.File]::ReadAllText($Path)
    $m = [regex]::Match($text, '(?m)^version\s*=\s*"([^"]+)"')
    if (-not $m.Success) { throw "No version in $Path" }
    $m.Groups[1].Value
}

function ConvertTo-RebarNoteText([string]$Text) {
    $t = [string]$Text
    $t = $t -replace 'vodka-launcher\.exe', 'rebar.exe'
    $t = $t -replace 'vodka\.exe', 'rebar.exe'
    $t = $t -replace 'LARP_', 'REBAR_'
    $t = $t -replace 'larp-', 'rebar-'
    $t = $t -replace '\bVODKA\b', 'Rebar'
    $t = $t -replace '\bvodka\b', 'Rebar'
    $t = $t -replace '\bLarp\b', 'Rebar'
    $t = $t -replace '\blarp\b', 'rebar'
    # vodka's GitHub issue and pull request links point at a repository that is gone and, after the
    # rename above, at one that never existed: keep the number and drop the link.
    $t = $t -replace '\[(#\d+)\]\(https?://github\.com/skuza-oss/[^)\s]+\)', '$1'
    $t
}

function Get-ChangelogSections([string]$Path) {
    $lines = [IO.File]::ReadAllLines($Path)
    $sections = New-Object System.Collections.Generic.List[object]
    $cur = $null
    foreach ($line in $lines) {
        if ($line -match '^##\s+(\d+\.\d+\.\d+)\s+-\s+(.+)$') {
            if ($null -ne $cur) { $sections.Add($cur) }
            $cur = [pscustomobject]@{
                Version = $Matches[1]
                Title = $Matches[2].Trim()
                Lines = New-Object System.Collections.Generic.List[string]
            }
            continue
        }
        if ($null -ne $cur) { [void]$cur.Lines.Add($line) }
    }
    if ($null -ne $cur) { $sections.Add($cur) }
    $sections
}

function ConvertTo-NoteMarkdown($Section) {
    $out = New-Object System.Collections.Generic.List[string]
    [void]$out.Add("# Rebar v$($Section.Version)")
    [void]$out.Add("")
    [void]$out.Add((ConvertTo-RebarNoteText $Section.Title))
    $heading = ""
    foreach ($raw in $Section.Lines) {
        $line = [string]$raw
        if ($line -match '^###\s+(.+)$') {
            $heading = ConvertTo-RebarNoteText $Matches[1].Trim()
            [void]$out.Add("")
            [void]$out.Add("## $heading")
            continue
        }
        if ($line -match '^[-*]\s+(.+)$') {
            $item = ConvertTo-RebarNoteText $Matches[1].Trim()
            # Drop markdown bold markers; the What's New parser shows plain bullets.
            $item = $item -replace '\*\*', ''
            [void]$out.Add("- $item")
            continue
        }
        if ($line -match '^\*\*(.+)\*\*\s*$' -and $heading -eq "") {
            [void]$out.Add("")
            [void]$out.Add((ConvertTo-RebarNoteText ($Matches[1] -replace '\*\*', '')))
        }
    }
    (($out -join "`r`n") + "`r`n")
}

$current = Get-CargoVersion $cargo
$sections = @(Get-ChangelogSections $Changelog)
$byVer = @{}
foreach ($s in $sections) { $byVer[$s.Version] = $s }

$wrote = New-Object System.Collections.Generic.List[string]
foreach ($s in $sections) {
    $path = Join-Path $notesDir ("v{0}.md" -f $s.Version)
    if (Test-Path -LiteralPath $path) { continue }
    # Only fill versions at or below the build we are shipping, and only from 0.8.0 onward
    # so older hand-kept history is not flooded by a first automation run.
    if ([version]$s.Version -gt [version]$current) { continue }
    if ([version]$s.Version -lt [version]"0.8.0") { continue }
    $md = ConvertTo-NoteMarkdown $s
    if ($DryRun) {
        Write-Host "DryRun: would write $path"
    } else {
        [IO.File]::WriteAllText($path, $md, [Text.UTF8Encoding]::new($false))
        Write-Host "wrote $path"
    }
    [void]$wrote.Add($path)
}

$need = Join-Path $notesDir ("v{0}.md" -f $current)
if (-not (Test-Path -LiteralPath $need)) {
    if ($byVer.ContainsKey($current)) {
        throw "What's New is still missing $need after generation."
    }
    throw "What's New has no launcher\relnotes\v$current.md and CHANGELOG.md has no $current section."
}

$plain = Join-Path $notesDir "CHANGELOG.txt"
$readmeLib = Join-Path $Repo "scripts\build\package-readme.ps1"
if (-not (Test-Path -LiteralPath $readmeLib)) { throw "Missing $readmeLib" }
. $readmeLib
if ($DryRun) {
    Write-Host "DryRun: would write $plain"
} else {
    [void](Write-RebarPlainChangelogFile $notesDir $plain)
    Write-Host "wrote $plain"
}

Write-Host "What's New includes v$current ($($wrote.Count) new file(s))."
