# scripts/build/package-readme.ps1: turn launcher What's New markdown into the plain
# README.txt that ships beside rebar.exe. ASCII, Windows PowerShell 5.1, CRLF.
# Dot-source this file, or run it to write launcher\relnotes\CHANGELOG.txt.

function Convert-RebarNoteMarkdownToPlain([string]$Markdown) {
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($raw in @(([string]$Markdown) -split "`r?`n")) {
        $line = [string]$raw
        $trim = $line.Trim()
        if ($trim -eq "") {
            if ($out.Count -gt 0 -and $out[$out.Count - 1] -ne "") { [void]$out.Add("") }
            continue
        }
        if ($trim -match '^#{1,3}\s+(.+)$') {
            $text = ($Matches[1] -replace '\*\*', '').Trim()
            if ($out.Count -gt 0 -and $out[$out.Count - 1] -ne "") { [void]$out.Add("") }
            [void]$out.Add($text.ToUpperInvariant())
            [void]$out.Add("")
            continue
        }
        if ($trim -match '^[-*]\s+(.+)$') {
            $item = ($Matches[1] -replace '\*\*', '').Trim()
            [void]$out.Add("  * $item")
            continue
        }
        [void]$out.Add(($trim -replace '\*\*', ''))
    }
    while ($out.Count -gt 0 -and $out[$out.Count - 1] -eq "") { $out.RemoveAt($out.Count - 1) }
    (($out -join "`r`n") + "`r`n")
}

function Get-RebarRelnoteFiles([string]$NotesDir) {
    if (-not [IO.Directory]::Exists($NotesDir)) { return @() }
    @(Get-ChildItem -LiteralPath $NotesDir -Filter "v*.md" -File -ErrorAction SilentlyContinue | Sort-Object {
        $name = [IO.Path]::GetFileNameWithoutExtension($_.Name)
        $ver = $name
        if ($ver.StartsWith("v")) { $ver = $ver.Substring(1) }
        try { [version]($ver -replace '-.*$', '') } catch { [version]"0.0.0" }
    } -Descending)
}

function New-RebarPlainChangelog([string]$NotesDir) {
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($f in @(Get-RebarRelnoteFiles $NotesDir)) {
        $md = [IO.File]::ReadAllText($f.FullName)
        [void]$parts.Add((Convert-RebarNoteMarkdownToPlain $md).TrimEnd())
        [void]$parts.Add("")
    }
    (($parts -join "`r`n").TrimEnd() + "`r`n")
}

function New-RebarPackageReadme([string]$Version, [string]$PackageName, [string]$NotesDir) {
    $nl = "`r`n"
    $head = @(
        "Rebar $Version",
        "",
        "This folder is $PackageName. It contains rebar.exe, INSTALL.bat, and this README.",
        "",
        "Install",
        "  Run INSTALL.bat in this folder.",
        "  INSTALL.bat copies this build to C:\Rebar\builds\$PackageName",
        "  and asks in a Windows popup whether to add a desktop shortcut named Rebar.",
        "  If that shortcut is already on the desktop, the popup says it will be updated.",
        "",
        "Start",
        "  Double-click the Rebar shortcut if you added one, or rebar.exe in the installed folder.",
        "  Saves, settings, and downloaded runtimes stay in C:\Rebar and",
        "  %LOCALAPPDATA%\rebar.",
        "",
        "Updates",
        "  The launcher checks GitHub for Rebar-v* releases and can install the",
        "  matching zip. You can also run INSTALL.bat from a newer zip.",
        "",
        "Release notes and changelog",
        ""
    ) -join $nl
    $head + $nl + (New-RebarPlainChangelog $NotesDir)
}

function Write-RebarPlainChangelogFile([string]$NotesDir, [string]$Path) {
    $text = New-RebarPlainChangelog $NotesDir
    $dir = [IO.Path]::GetDirectoryName($Path)
    if ($dir -ne "" -and -not [IO.Directory]::Exists($dir)) { [void][IO.Directory]::CreateDirectory($dir) }
    [IO.File]::WriteAllText($Path, $text, [System.Text.Encoding]::ASCII)
    $Path
}

$dotSourced = $MyInvocation.InvocationName -eq "." -or $MyInvocation.Line -match '^\s*\.'
if (-not $dotSourced) {
    $repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $notes = Join-Path $repo "launcher\relnotes"
    $dest = Join-Path $notes "CHANGELOG.txt"
    [void](Write-RebarPlainChangelogFile $notes $dest)
    Write-Host "wrote $dest"
}
