# tests/ReleaseNotes.Tests.ps1: Markdown release notes parsing, filtering, merging, and outdated banner.

Assert-True (Test-RebarVersionVeryOld "0.5.0" "0.7.7") "2 minor versions behind is very old"
Assert-True (Test-RebarVersionVeryOld "0.7.7" "1.0.0") "new major version is very old"
Assert-False (Test-RebarVersionVeryOld "0.7.0" "0.7.7") "same minor series is not very old"
Assert-False (Test-RebarVersionVeryOld "0.6.9" "0.7.7") "1 minor version behind is not very old"

$md = @"
# Rebar v0.7.7

Summary line here.

## New
- Feature A
- Mods: Security: Verified SHA-256 check

## Fixed
- Crash on exit
"@

$parsed = ConvertFrom-ReleaseNoteMarkdown "v0.7.7" $md "2026-12-18" $false
Assert-Equal "v0.7.7" $parsed.Version "version parsed"
Assert-Equal "v0.7" $parsed.Series "series computed"
Assert-Equal "Summary line here." $parsed.Summary "summary captured"
Assert-Equal 3 $parsed.Items.Count "3 items parsed"
Assert-Equal "New" $parsed.Items[0].Kind "heading maps to New"
Assert-Equal "Security" $parsed.Items[1].Kind "inline Area: Kind: override recognized"
Assert-Equal "Fixed" $parsed.Items[2].Kind "Fixed heading recognized"
Assert-Equal 1 @(Get-FilteredReleaseItems $parsed "Fixed").Count "kind filter returns Fixed items only"

$mixed = @"
# Rebar v0.9.0

Summary.

## New
- First new item

## Frame pacing and CPU performance
- An improved item

## Fixed
- A fixed item

## New again
- Second new item
"@
$mixedParsed = ConvertFrom-ReleaseNoteMarkdown "v0.9.0" $mixed
$grouped = @(Get-FilteredReleaseItems $mixedParsed "All")
Assert-Equal "New" $grouped[0].Kind "grouped notes start with New"
Assert-Equal "First new item" $grouped[0].Text "the first New item stays first"
Assert-Equal "Second new item" $grouped[1].Text "later New items stay with the other New items"
Assert-Equal "Improved" $grouped[2].Kind "Improved follows the New group"
Assert-Equal "Fixed" $grouped[3].Kind "Fixed follows the Improved group"

# Bundled notes load cleanly from launcher\relnotes, and the current version is always present.
$appRoot = Split-Path -Parent $PSScriptRoot
$bundled = @(Get-BundledReleaseNotes $appRoot)
Assert-True ($bundled.Count -ge 1) "at least one bundled release note exists"
$current = "v" + (Get-RebarVersion)
Assert-Equal $current $bundled[0].Version "bundled What's New starts with the current Rebar version"
Assert-True ([IO.File]::Exists([IO.Path]::Combine($appRoot, "relnotes", "$current.md"))) "relnotes\$current.md exists for this build"

$overview = @"
![Rebar](https://raw.githubusercontent.com/UncleTyrone/Rebar-Desktop/refs/heads/main/docs/images/readme/hero.png)

Rebar runs the game on Windows from your own files.

## Launcher
- **Play** picks the build and game folder.
"@
$overviewParsed = ConvertFrom-ReleaseNoteMarkdown "v0.9.0" $overview
Assert-Equal "Rebar runs the game on Windows from your own files." $overviewParsed.Summary "image markdown is not the What's New summary"
Assert-Equal "Play picks the build and game folder." $overviewParsed.Items[0].Text "bold markers are stripped from a GitHub bullet"
Assert-False ($overviewParsed.Summary -match 'raw\.githubusercontent') "summary has no image URL"

$packed = [pscustomobject]@{
    Version = "v0.9.0"; Series = "v0.9"; PublishedAt = ""; Summary = "Packed summary."
    IsAvailable = $false; Items = @(); Raw = "packed"
}
$remoteRelease = [pscustomobject]@{
    tag_name = "Rebar-v0.9.0"; published_at = "2026-12-22T22:27:41Z"; body = $overview
}
$mergedSame = @(Merge-ReleaseNotes @($packed) @($remoteRelease) "0.9.0")
Assert-Equal 1 $mergedSame.Count "same version stays one card"
Assert-Equal "Packed summary." $mergedSame[0].Summary "What's New keeps the notes packed with this build"

$newer = [pscustomobject]@{
    tag_name = "Rebar-v0.9.1"; published_at = "2026-12-23T00:00:00Z"
    body = "![Rebar](https://example.com/hero.png)`n`nA newer release summary.`n`n## New`n- One change"
}
$mergedNewer = @(Merge-ReleaseNotes @($packed) @($newer) "0.9.0")
Assert-Equal "v0.9.1" $mergedNewer[0].Version "a newer GitHub release still appears"
Assert-Equal "A newer release summary." $mergedNewer[0].Summary "newer release summary skips the image line"

$updateInfo = [pscustomobject]@{ LatestVersion = "0.9.0"; Notes = $overview }
Assert-Equal "Smooth frame pacing, streaming improvements, live DLSS 5 controls and lighting fixes" (Get-RebarUpdateNotesText $updateInfo $appRoot) "Updates shows the packed 0.9.0 summary"
