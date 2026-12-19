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

# Bundled notes load cleanly from launcher\relnotes, and the current version is always present.
$appRoot = Split-Path -Parent $PSScriptRoot
$bundled = @(Get-BundledReleaseNotes $appRoot)
Assert-True ($bundled.Count -ge 1) "at least one bundled release note exists"
$current = "v" + (Get-RebarVersion)
Assert-Equal $current $bundled[0].Version "bundled What's New starts with the current Rebar version"
Assert-True ([IO.File]::Exists([IO.Path]::Combine($appRoot, "relnotes", "$current.md"))) "relnotes\$current.md exists for this build"
