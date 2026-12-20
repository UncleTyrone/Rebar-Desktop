# tests/Theme.Tests.ps1: theme tokens, portable.txt detection, UI scale, and New-tag helpers.

$modes = @(Get-RebarThemeModes)
Assert-Equal 3 $modes.Count "three theme modes offered (dark, light, system)"
Assert-Equal "dark" (Resolve-RebarTheme "dark") "explicit dark resolves to dark"
Assert-Equal "light" (Resolve-RebarTheme "light") "explicit light resolves to light"
Assert-Equal "dark" (Resolve-RebarTheme "unknown-mode") "unknown theme falls back to dark"

$darkTokens = Get-RebarThemeTokens "dark"
$lightTokens = Get-RebarThemeTokens "light"
Assert-Equal "#110D1C" $darkTokens["Night"] "Vice-Sunset Dark keeps signature Night color"
Assert-True ($lightTokens["Night"] -ne $darkTokens["Night"]) "Light theme has distinct background"
Assert-Equal $darkTokens.Count $lightTokens.Count "dark and light define identical token keys"

# New-tag seen tracking
Assert-False (Test-NewTagSeen "" "portwatch") "unseen tag is false"
$seen = Add-SeenNewTag "" "portwatch"
Assert-True (Test-NewTagSeen $seen "portwatch") "added tag is marked seen"
$seen2 = Add-SeenNewTag $seen "PORTWATCH"
Assert-Equal $seen $seen2 "duplicate tag is deduplicated case-insensitively"

# Portable mode detection (portable.txt beside AppRoot)
$tmpPort = New-TempDir "portable"
Assert-False (Test-RebarPortableMode "" $tmpPort) "no portable.txt -> standard mode"
[IO.File]::WriteAllText([IO.Path]::Combine($tmpPort, "portable.txt"), "")
Assert-True (Test-RebarPortableMode "" $tmpPort) "portable.txt enables portable mode"
Assert-Equal ([IO.Path]::Combine($tmpPort, "LauncherData\rebar")) (Get-PortableHomeDir "" $tmpPort) "portable dir lives under LauncherData\rebar"

# Settings persistence of new shell fields
$s = New-RebarSettings
Assert-Equal "dark" $s.Theme "default theme is dark"
Assert-Equal "en" $s.Language "default language is en"
Assert-Equal 100 $s.UiScale "default UI scale is 100"
Assert-False $s.SidebarCollapsed "sidebar expanded by default"
Assert-False $s.StartMaximized "window not maximized by default"
Assert-True $s.RememberWindowState "window size is remembered by default"
Assert-True $s.AutoRuntimes "runtimes install automatically by default"
