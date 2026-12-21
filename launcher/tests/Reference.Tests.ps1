# tests/Reference.Tests.ps1: what larp recommends is read LIVE from the files that ship with it
# (docs\launchers\*.bat and docs\environment-variables.md; in the launcher payload they are all
# in launcher\reference\). The real files are parsed and checked against the source; a modified copy
# shows the parsing is live: a changed .bat or a new doc row reaches the launch with no launcher edit.

$repoRoot = Split-Path -Parent $RebarAppRoot
$realDirs = @(Get-ReferenceDirs $RebarAppRoot)
Assert-True ($realDirs.Count -ge 1 -and [IO.Directory]::Exists($realDirs[0])) "a reference folder is found (launcher\reference, else ..\docs\launchers and ..\docs)"
# ..\docs also contains docs\launchers, so one file can be listed twice: keep one per file name.
$realFiles = @($realDirs | ForEach-Object { Get-ChildItem -LiteralPath $_ -Recurse -File } | Group-Object Name | ForEach-Object { $_.Group[0] })
$realDir = [string]$realDirs[0]
$ref = Get-Reference -AppRoot $RebarAppRoot

# ---------------------------------------------------------------- the real files

$expected = @("3-Play-SeriesS-KBM", "3-Play-SeriesX-KBM", "4-Play-SeriesS-Gamepad-Xbox", "4-Play-SeriesX-Gamepad-Xbox", "5-Play-SeriesS-Gamepad-PS", "5-Play-SeriesX-Gamepad-PS")
Assert-Equal $expected @($ref.Profiles | ForEach-Object { [string]$_.Id }) "the profiles are the larp play batch files, discovered by file name"
foreach ($pr in @($ref.Profiles)) {
    Assert-Equal 0 @($pr.Unrecognised).Count "$($pr.Id): every line of the .bat is understood ($(@($pr.Unrecognised) -join ' | '))"
    Assert-True ($pr.Console -in @("series-x", "series-s")) "$($pr.Id): the console comes from its run line ($($pr.Console))"
    Assert-True (@($pr.Args) -contains "--execute") "$($pr.Id): the run line's arguments are parsed, not assumed (--execute is one of them)"
    Assert-True ($pr.Env.Contains("REBAR_CONTROLS")) "$($pr.Id): its set lines become its recommended environment"
}
Assert-Equal 0 @($ref.Warnings).Count "the real files give no warnings ($(@($ref.Warnings) -join ' | '))"
Assert-Equal "3-Play-SeriesS-KBM" $ref.DefaultProfile "Series S with keyboard and mouse is the default profile"
$labels = @($ref.Profiles | ForEach-Object { [string]$_.Label })
Assert-True (@($labels | Where-Object { $_ -match 'Series X' -and $_ -match 'Keyboard' }).Count -eq 1 -and @($labels | Where-Object { $_ -match 'PS' -or $_ -match 'PlayStation' }).Count -ge 2) "the labels come from the .bat titles ($($labels -join '; '))"
$kbmS = Get-ReferenceProfile $ref "3-Play-SeriesS-KBM"
$kbmX = Get-ReferenceProfile $ref "3-Play-SeriesX-KBM"
Assert-Equal "series-s" $kbmS.Console "the Series S profile runs --console series-s"
Assert-Equal "series-x" $kbmX.Console "the Series X profile runs --console series-x"
Assert-Equal "mnk" $kbmX.Env["REBAR_CONTROLS"] "a set line is read: REBAR_CONTROLS=mnk"
Assert-False ($kbmX.Env.Contains("REBAR_GAME_DIR") -or $kbmX.Env.Contains("REBAR_CACHE_DIR") -or $kbmX.Env.Contains("REBAR_ROOT")) "lines that only compute the launcher's own paths are not recommendations"
Assert-True ($kbmX.Env["REBAR_DLSS_PATH"] -eq '%REBAR_ROOT%\bin\dlss') "a path under the package is kept raw and resolved at launch"

# the catalog
Assert-True (@($ref.Catalog.Rows).Count -ge 60) "the environment document gives the switch catalog ($(@($ref.Catalog.Rows).Count) rows)"
Assert-True (@($ref.Catalog.Sections).Count -ge 3) "grouped by the document's own sections ($((@($ref.Catalog.Sections | ForEach-Object { $_.id })) -join ', '))"
$mouse = @($ref.Catalog.Rows | Where-Object { $_.key -ceq "REBAR_MOUSE_CAMERA" })
Assert-True ($mouse.Count -eq 1 -and @($mouse[0].choices).Count -ge 2 -and [string]$mouse[0].about -ne "") "a row has its values, default and description (REBAR_MOUSE_CAMERA)"
Assert-True (@($ref.Catalog.Commands | Where-Object { $_.command -match '^nv-profile' }).Count -ge 1 -and @($ref.Catalog.Commands | Where-Object { $_.command -match '^prepare-shaders' }).Count -ge 1) "the CLI table gives the commands"
Assert-True (@($ref.Catalog.CliFlags | Where-Object { $_.name -eq "--stream-budget" -and $_.takesValue }).Count -eq 1) "and the run flags that take a value"
Assert-True (@($ref.Catalog.CliFlags | Where-Object { $_.name -eq "--card-budget" -and $_.takesValue }).Count -eq 1) "and card-budget is documented like stream-budget"
Assert-Equal "off,2x,3x,4x,5x,6x" (@(Get-ChoiceTokens '`off`, `2x`..`6x` (or `0`..`6`)') -join ",") "a range with a unit is its steps; a range of plain numbers stays out (REBAR_FRAME_GENERATION)"
Assert-Equal "" (@(Get-ChoiceTokens '`-2.0` .. `+2.0`') -join ",") "a written range of numbers is not a choice"
Assert-Equal "1x" (@(Get-ChoiceTokens '`1x`, `2x`..`9y`') -join ",") "different units on the two ends: not expanded"
$fg = @($ref.Catalog.Rows | Where-Object { $_.key -eq "REBAR_FRAME_GENERATION" })
Assert-True ($fg.Count -eq 1 -and (@($fg[0].choices) -join ",") -eq "off,2x,3x,4x,5x,6x") "the frame generation multiplier has every choice, so Game Settings shows it"
Assert-True (@(Get-GameSettingRows | Where-Object { $_.key -eq "REBAR_FRAME_GENERATION" }).Count -eq 1) "and Game Settings has a row for it"
$fr = @(Get-GameSettingRows | Where-Object { $_.key -eq "REBAR_FRAME_RATE" })
Assert-True ($fr.Count -eq 1) "Game Settings has a frame-rate cap row"
Assert-Equal ",20,30,40,60,90,120,144,165,240,1000" (@($fr[0].values | ForEach-Object { [string]$_.value }) -join ",") "the frame-rate cap offers vodka's 20 plus the documented values and the launcher's higher ones, once each"
Assert-Equal "Unlimited" ([string]@($fr[0].values | Where-Object { $_.value -eq "1000" })[0].label) "1000, the most the switch takes, is labelled Unlimited"
Assert-True ([string]$fr[0].about -match 'Frame generation multiplies' -and [string]@($fr[0].values | Where-Object { $_.value -eq "1000" })[0].tip -match 'No cap') "and the row says what Unlimited and frame generation give"

# Game Settings categories: small groups of related switches, in a fixed order
$gRows = @(Get-GameSettingRows)
$pageOf = @{}; foreach ($r in $gRows) { $pageOf[[string]$r.key] = [string]$r.page }
Assert-Equal "upscaling" $pageOf["REBAR_UPSCALER"] "the upscaler is under Upscaling"
Assert-Equal "upscaling" $pageOf["REBAR_UPSCALER_SCALE"] "with its scale"
foreach ($k in "REBAR_FRAME_GENERATION", "REBAR_FRAME_GENERATOR", "REBAR_REFLEX", "REBAR_MFG_UNLOCKER") { Assert-Equal "frame-generation" $pageOf[$k] "$k is under Frame gen" }
Assert-Equal "display" $pageOf["REBAR_FRAME_RATE"] "the frame-rate cap is under Display"
Assert-Equal "diagnostics" $pageOf["REBAR_DLSS_LOG"] "the DLSS log is under Diagnostics, not among the picture settings"
Assert-Equal "controls" $pageOf["REBAR_DS_TRIGGERS"] "DualSense switches are under Controls"
Assert-True (@(Get-GamePageOrder).Count -le 12) "the categories fit one row of chips ($(@(Get-GamePageOrder).Count))"
$order = @(Get-GamePageOrder)
Assert-Equal "display" $order[0] "Display is the first category"
Assert-True ($order.IndexOf("upscaling") -eq 1 -and $order.IndexOf("frame-generation") -eq 2) "then Upscaling and Frame gen"
Assert-True ($order.IndexOf("diagnostics") -gt $order.IndexOf("performance")) "Diagnostics after Performance"
$fgRows = @($gRows | Where-Object { $_.page -eq "frame-generation" } | ForEach-Object { [string]$_.key })
Assert-Equal "REBAR_FRAME_GENERATION" $fgRows[0] "inside a category the rows keep the category's own order (the multiplier first)"
$seq = @($gRows | ForEach-Object { [string]$_.page })
$runs = 1; for ($i = 1; $i -lt $seq.Count; $i++) { if ($seq[$i] -cne $seq[$i - 1]) { $runs++ } }
Assert-Equal @($order).Count $runs "the rows come category by category, each in one run"
Assert-Equal "other" (Get-GameGroupOf "REBAR_NOT_IN_A_GROUP") "a switch in no category goes to Other"
Assert-True ((Get-GamePageBlurb "upscaling") -match 'DLSS') "each category has its own description"
Assert-Equal "DS trigger strength" (Format-SwitchLabel "REBAR_DS_TRIGGER_STRENGTH") "labels keep acronyms in capitals"
Assert-Equal "HUD scale" (Format-SwitchLabel "REBAR_HUD_SCALE") "at the start too"
Assert-Equal "Frame rate" (Format-SwitchLabel "REBAR_FRAME_RATE") "and plain words stay as they were"
Assert-True (@($ref.HeapChoices).Count -ge 2 -and @($ref.HeapChoices | Where-Object { $_.Mb -eq 2048 }).Count -eq 1) "the NVIDIA shader heap choices come from the helper .bat"

# every switch a profile recommends is documented, or exists in the source
$catalogKeys = @{}
foreach ($r in @($ref.Catalog.Rows)) { $catalogKeys[[string]$r.key] = $true }
$recommendedNames = @{}
foreach ($pr in @($ref.Profiles)) { foreach ($k in @($pr.Env.Keys)) { $recommendedNames[[string]$k] = $true } }
Assert-True ($recommendedNames.Count -ge 8) "the profiles recommend switches ($($recommendedNames.Count))"
$cratesDir = [IO.Path]::Combine($repoRoot, "crates")
$sourceText = $null
if ([IO.Directory]::Exists($cratesDir)) {
    $sb = New-Object System.Text.StringBuilder
    foreach ($f in [IO.Directory]::EnumerateFiles($cratesDir, "*.rs", [IO.SearchOption]::AllDirectories)) { [void]$sb.Append([IO.File]::ReadAllText($f)) }
    foreach ($f in [IO.Directory]::EnumerateFiles([IO.Path]::Combine($repoRoot, "apps"), "*.rs", [IO.SearchOption]::AllDirectories)) { [void]$sb.Append([IO.File]::ReadAllText($f)) }
    $sourceText = $sb.ToString()
}
foreach ($name in @($recommendedNames.Keys | Sort-Object)) {
    $documented = $catalogKeys.ContainsKey($name)
    $inSource = $false
    if (-not $documented -and $null -ne $sourceText) { $inSource = $sourceText.Contains($name.Substring("REBAR_".Length)) }
    Assert-True ($documented -or $inSource) "the recommended $name is in the catalog or in the source (crates)"
}
foreach ($pr in @($ref.Profiles)) {
    foreach ($a in @($pr.Args)) {
        if ($a -like "--*" -and $null -ne $sourceText) {
            Assert-True ($sourceText.Contains($a.Substring(2)) -or @($ref.Catalog.CliFlags | Where-Object { $_.name -eq $a }).Count -gt 0) "$($pr.Id): the argument $a is a flag rebar.exe knows"
        }
    }
}

# the profile environment resolves against the launcher's folders
$tfolders = [ordered]@{ Root = "Q:\Rebar"; GameDir = "Q:\Game"; SourceDir = ""; FidelityFxDir = ""; DataDir = "Q:\Rebar\data"; CacheDir = "Q:\Rebar\cache" }
Assert-Equal 'Q:\Rebar\bin\dlss' (Resolve-BatValue '%REBAR_ROOT%\bin\dlss' $tfolders) "%REBAR_ROOT% resolves against the Rebar folder"
Assert-Equal 'Q:\Game\x' (Resolve-BatValue '%REBAR_GAME_DIR%\x' $tfolders) "%REBAR_GAME_DIR% resolves against the game folder"

# ---------------------------------------------------------------- the parsing is live: a modified copy

$fx = New-TempDir "reference-fixture [live]"
$fxDocs = [IO.Path]::Combine($fx, "docs")
[void][IO.Directory]::CreateDirectory($fxDocs)
foreach ($f in @($realFiles | Where-Object { $_.Extension -eq ".bat" -or $_.Name -eq "environment-variables.md" })) { [IO.File]::Copy($f.FullName, [IO.Path]::Combine($fxDocs, $f.Name)) }
$oldRef = $env:REBAR_LAUNCHER_REFERENCE
try {
    $env:REBAR_LAUNCHER_REFERENCE = $fxDocs
    Assert-Equal $fxDocs (Get-ReferenceDir $RebarAppRoot) "REBAR_LAUNCHER_REFERENCE points the launcher at another reference folder"
    $same = Get-Reference
    Assert-Equal @($expected) @($same.Profiles | ForEach-Object { [string]$_.Id }) "an unchanged copy parses to the same profiles"

    # 1. change a recommended value, add a switch, add a run flag with a value
    $xbat = [IO.Path]::Combine($fxDocs, "3-Play-SeriesS-KBM.bat")
    $text = [IO.File]::ReadAllText($xbat)
    Assert-True ($text -match 'set "REBAR_PRELOAD_THREADS=high"') "(the fixture starts from the real line)"
    $text = $text.Replace('set "REBAR_PRELOAD_THREADS=high"', 'set "REBAR_PRELOAD_THREADS=low"' + "`r`n" + 'set "REBAR_FIXTURE_NEW=7"')
    $text = [regex]::Replace($text, '(\bbin\\rebar\.exe\x27?\)?\s+run\s+\$env:REBAR_GAME_EXE\s+--console series-s --execute)', '$1 --stream-budget 2500')
    [IO.File]::WriteAllText($xbat, $text)
    # 2. a new doc row for the new switch
    $md = [IO.Path]::Combine($fxDocs, "environment-variables.md")
    $mdLines = New-Object System.Collections.Generic.List[string]
    $added = $false
    foreach ($line in [IO.File]::ReadAllLines($md)) {
        $mdLines.Add($line)
        if (-not $added -and $line -match '^\|\s*`REBAR_MOUSE_CAMERA`') { $mdLines.Add('| `REBAR_FIXTURE_NEW` | `0`, `7` | `0` | A switch only the fixture documents. |'); $added = $true }
    }
    Assert-True $added "(the fixture found a row to add its own after)"
    [IO.File]::WriteAllLines($md, $mdLines.ToArray())
    # 3. a new profile file, discovered by its name alone
    $newBat = [IO.Path]::Combine($fxDocs, "6-Play-SeriesX-Fixture.bat")
    [IO.File]::WriteAllText($newBat, ([IO.File]::ReadAllText($xbat) -replace '(?m)^title .*$', 'title Rebar - Series X (Fixture)'))

    $live = Get-Reference
    Assert-Equal 7 @($live.Profiles).Count "a new .bat file is a new profile with no launcher edit"
    Assert-True (@($live.Profiles | Where-Object { $_.Id -ceq "6-Play-SeriesX-Fixture" -and $_.Label -eq "Series X (Fixture)" }).Count -eq 1) "named from its title"
    Assert-Equal "low" (Get-ReferenceProfile $live "3-Play-SeriesS-KBM").Env["REBAR_PRELOAD_THREADS"] "a changed value in a .bat is the new recommendation"
    Assert-True (@($live.Catalog.Rows | Where-Object { $_.key -ceq "REBAR_FIXTURE_NEW" }).Count -eq 1) "a new row of the document is in the catalog"
    Assert-True (@($live.Catalog.Rows | Where-Object { $_.key -ceq "REBAR_FIXTURE_NEW" })[0].choices -contains "7") "with its values"
    Assert-Equal 0 @($live.Warnings).Count "and nothing to warn about"

    $fs = New-RebarSettings
    Assert-Equal "3-Play-SeriesS-KBM" ([string]$fs.Preset) "settings start on the default profile"
    $fenv = Get-GameEnvironment $fs $tfolders
    Assert-Equal "low" $fenv["REBAR_PRELOAD_THREADS"] "the launch environment carries the changed value"
    Assert-Equal "7" $fenv["REBAR_FIXTURE_NEW"] "and the new switch"
    Assert-True ((Get-GameArguments $fs $tfolders).EndsWith("--console series-s --execute --stream-budget 2500 -- -skipToIIS")) "and the run flag with its value, in the profile's own order ($(Get-GameArguments $fs $tfolders))"
    Assert-True (@(Get-RebarPresets).Count -ge 1 -and (Get-RebarPresets).Contains("6-Play-SeriesX-Fixture")) "the new profile is offered"
    $fixtureRow = @(Get-GameSettingRows | Where-Object { $_.key -ceq "REBAR_FIXTURE_NEW" })
    Assert-Equal 1 $fixtureRow.Count "and the new switch is a row of the Game page"

    # 4. user deltas follow: an override sticks, an untouched switch follows the next change
    Set-SwitchValue $fs "REBAR_PRELOAD_THREADS" "max"
    $savedPath = [IO.Path]::Combine($fx, "settings.json")
    Save-RebarSettings $fs $savedPath
    $json = [IO.File]::ReadAllText($savedPath) | ConvertFrom-Json
    Assert-Equal "max" $json.Overrides.REBAR_PRELOAD_THREADS "the file holds the override"
    Assert-True ($null -eq $json.Overrides.PSObject.Properties["REBAR_FIXTURE_NEW"] -and $null -eq $json.Overrides.PSObject.Properties["REBAR_CONTROLS"]) "and only the override: not the recommendation"
    $text = [IO.File]::ReadAllText($xbat).Replace('set "REBAR_FIXTURE_NEW=7"', 'set "REBAR_FIXTURE_NEW=0"').Replace('set "REBAR_PRELOAD_THREADS=low"', 'set "REBAR_PRELOAD_THREADS=medium"')
    [IO.File]::WriteAllText($xbat, $text)   # vodka changes its recommendation after a sync
    $back = (Read-RebarSettings $savedPath).Settings
    $benv = Get-GameEnvironment $back $tfolders
    Assert-Equal "max" $benv["REBAR_PRELOAD_THREADS"] "the user's override survives a changed recommendation"
    Assert-Equal "0" $benv["REBAR_FIXTURE_NEW"] "a switch the user did not override follows the new recommendation"

    # 5. a line the parser does not understand is reported, not dropped silently
    [IO.File]::WriteAllText($xbat, ([IO.File]::ReadAllText($xbat).Replace('set "REBAR_FIXTURE_NEW=0"', 'set "REBAR_FIXTURE_NEW=0"' + "`r`n" + 'call mystery-step.cmd --now')))
    $odd = Get-Reference
    $oddProfile = Get-ReferenceProfile $odd "3-Play-SeriesS-KBM"
    Assert-True (@($oddProfile.Unrecognised).Count -eq 1 -and $oddProfile.Unrecognised[0] -match 'mystery-step') "an unrecognised line is kept in the profile ($(@($oddProfile.Unrecognised) -join ' | '))"
    Assert-True (@(Get-ProfileWarnings | Where-Object { $_ -match 'mystery-step' }).Count -eq 1) "and is a warning the UI shows"
    Assert-Equal "max" ((Get-GameEnvironment $back $tfolders)["REBAR_PRELOAD_THREADS"]) "the rest of the profile still works"
    Assert-True ((Get-Content ([IO.Path]::Combine($RebarAppRoot, "lib\Ui.ps1")) -Raw).Contains("Get-ProfileWarnings")) "the window reads those warnings"
    # a conditional setting is not silently treated as unconditional either
    [IO.File]::WriteAllText($xbat, ([IO.File]::ReadAllText($xbat).Replace("call mystery-step.cmd --now`r`n", 'if exist "%REBAR_ROOT%\x" (' + "`r`n" + '    set "REBAR_FIXTURE_COND=1"' + "`r`n" + ')' + "`r`n")))
    $cond = Get-ReferenceProfile (Get-Reference) "3-Play-SeriesS-KBM"
    Assert-False $cond.Env.Contains("REBAR_FIXTURE_COND") "a setting inside an if block is not taken as unconditional"
    Assert-True (@($cond.Unrecognised | Where-Object { $_ -match 'conditional' }).Count -eq 1) "it is reported as a conditional setting"

    # 6. a profile that vanished falls back, with a note
    [IO.File]::Delete($newBat)
    $fs2 = New-RebarSettings
    Set-SettingsPreset $fs2 "3-Play-SeriesX-KBM"
    Save-RebarSettings $fs2 $savedPath
    [IO.File]::Delete([IO.Path]::Combine($fxDocs, "3-Play-SeriesX-KBM.bat"))
    $gone = Read-RebarSettings $savedPath
    Assert-Equal "3-Play-SeriesS-KBM" ([string]$gone.Settings.Preset) "a profile whose file is gone falls back to the default one"
    Assert-True (@($gone.FellBack | Where-Object { $_ -match '3-Play-SeriesX-KBM' }).Count -eq 1) "and says so"
} finally {
    $env:REBAR_LAUNCHER_REFERENCE = $oldRef
}

# ---------------------------------------------------------------- where the files are looked for

$app1 = New-TempDir "app-with-reference"
$ref1 = [IO.Path]::Combine($app1, "reference")
[void][IO.Directory]::CreateDirectory($ref1)
[IO.File]::WriteAllText([IO.Path]::Combine($ref1, "environment-variables.md"), "# x`r`n")
$envKeep = $env:REBAR_LAUNCHER_REFERENCE
try {
    $env:REBAR_LAUNCHER_REFERENCE = ""
    Assert-Equal $ref1 (Get-ReferenceDir $app1) "launcher\reference (the payload) is preferred"
    $app2 = New-TempDir "app-with-docs"
    $launcherDir = [IO.Path]::Combine($app2, "launcher")
    [void][IO.Directory]::CreateDirectory($launcherDir)
    [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($app2, "docs"))
    [IO.File]::WriteAllText([IO.Path]::Combine($app2, "docs", "environment-variables.md"), "# x`r`n")
    Assert-Equal ([IO.Path]::Combine($app2, "docs")) ([string]@(Get-ReferenceDirs $launcherDir)[0]) "without launcher\reference the repository's ..\docs is read"
    [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($app2, "docs", "launchers"))
    [IO.File]::WriteAllText([IO.Path]::Combine($app2, "docs", "launchers", "3-Play-SeriesX-Fixture.bat"), "@echo off`r`n`"%REBAR_ROOT%\bin\rebar.exe`" run `"%REBAR_GAME_DIR%\game_scarlett_master.exe`" --console series-x --execute`r`n")
    Assert-Equal @([IO.Path]::Combine($app2, "docs", "launchers"), [IO.Path]::Combine($app2, "docs")) @(Get-ReferenceDirs $launcherDir) "in the repository the batch files (docs\launchers) and the documents (docs) are both read"
    Assert-Equal "3-Play-SeriesX-Fixture" (Get-Reference -AppRoot $launcherDir).DefaultProfile "and a profile found there is used"
    $app3 = New-TempDir "app-with-nothing"
    Assert-Equal "" (Get-ReferenceDir ([IO.Path]::Combine($app3, "launcher"))) "with neither there is no reference folder"
    $empty = Get-Reference -Dir ([IO.Path]::Combine($app3, "nothing here"))
    Assert-True (@($empty.Profiles).Count -eq 0 -and @($empty.Warnings).Count -ge 1) "and the launcher says what is missing instead of inventing a profile"
} finally {
    $env:REBAR_LAUNCHER_REFERENCE = $envKeep
}

# The Setup guide button opens frame-generation.md: it must exist, and be packed into rebar.exe's reference files
$guide = Find-ReferenceDoc "frame-generation.md"
Assert-True ($guide -ne "" -and [IO.File]::Exists($guide)) "the frame generation setup guide exists"
Assert-True (([IO.File]::ReadAllText($guide)) -match 'OptiScaler') "and covers OptiScaler"
$packList = [IO.File]::ReadAllText([IO.Path]::GetFullPath([IO.Path]::Combine((Get-LauncherDir), "..\apps\rebar\build_rebar.rs")))
Assert-True ($packList.Contains('"docs/frame-generation.md"')) "and rebar.exe packs it with the other reference files"
