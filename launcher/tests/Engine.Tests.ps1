# tests/Engine.Tests.ps1: what the launcher sends is what the engine reads. A setting the launcher shows
# must reach the game as a value the game takes, or the game boots with something other than the choice
# (1440p sent as a word the game did not read booted at 4K).

$folders = [ordered]@{ Root = "C:\R"; GameDir = "D:\G"; SourceDir = ""; FidelityFxDir = ""; DataDir = "C:\D"; CacheDir = "C:\C" }

# ---- resolution: the game takes a size
foreach ($pair in @(
        @("2160p", "3840x2160"), @("4k", "3840x2160"), @("1440p", "2560x1440"), @("1080p", "1920x1080"), @("936p", "1664x936"), @("720p", "1280x720"),
        @("3440x1440", "3440x1440"), @("2560X1600", "2560x1600"), @(" 1920 x 1200 ", "1920x1200"))) {
    $s = New-RebarSettings
    Set-SwitchValue $s "REBAR_RESOLUTION" ([string]$pair[0])
    Assert-Equal ([string]$pair[1]) ([string](Get-GameEnvironment $s $folders -NoRuntimes)["REBAR_RESOLUTION"]) "resolution '$($pair[0])' is sent as $($pair[1])"
}
$sAuto = New-RebarSettings
Assert-False ((Get-GameEnvironment $sAuto $folders -NoRuntimes).Contains("REBAR_RESOLUTION")) "the game's own resolution sends nothing"
Assert-Equal "banana" (ConvertTo-EngineResolution "banana") "a value that names no size is left as it is"

# every size the launcher offers is one the game lists (the launcher's copy of the in-game option's choices)
$gameSizes = @()
foreach ($o in @(([IO.File]::ReadAllText((Join-Path $RebarAppRoot "lib\GameSettings.json")) | ConvertFrom-Json).settings)) {
    if ([string]$o.key -ceq "resolution") { $gameSizes = @($o.choices) }
}
Assert-True ($gameSizes.Count -ge 10) "the game's size list is known ($($gameSizes.Count))"
$resRow = @(Get-GameSettingRows | Where-Object { [string]$_.key -ceq "REBAR_RESOLUTION" })[0]
foreach ($v in @($resRow.values | Where-Object { [string]$_.value -ne "" })) {
    $sent = ConvertTo-EngineResolution ([string]$v.value)
    Assert-True ($gameSizes -contains $sent) "the resolution choice '$($v.value)' is sent as $sent, a size the game lists"
}

# ---- numbers the game clamps or ignores: the launcher offers none out of range
foreach ($key in "REBAR_DRAW_SCALE", "REBAR_CROWD_DENSITY", "REBAR_TRAFFIC_DENSITY") {
    $row = @(Get-GameSettingRows | Where-Object { [string]$_.key -ceq $key })[0]
    foreach ($v in @($row.values | Where-Object { [string]$_.value -ne "" })) {
        $n = [double]::Parse([string]$v.value, [Globalization.CultureInfo]::InvariantCulture)
        Assert-True ($n -le 1.5) "$key offers $($v.value): the game ignores more than 1.5"
    }
}

# ---- named values: only words the game reads
$rr = @(Get-GameSettingRows | Where-Object { [string]$_.key -ceq "REBAR_RR_PRESET" })[0]
foreach ($v in @($rr.values | Where-Object { [string]$_.value -ne "" })) {
    Assert-True ([string]$v.value -imatch '^(default|[a-gj-m])$') "the Ray Reconstruction preset '$($v.value)' is a letter the game reads"
}
$dp = @(Get-GameSettingRows | Where-Object { [string]$_.key -ceq "REBAR_DLSS_PRESET" })[0]
Assert-Equal "K" ([string]$dp.defaultText) "the DLSS model the game asks for on its own is K"
$i8 = (Get-SwitchChoiceSpec)["REBAR_DLSS_INT8"]
Assert-True (@($i8.Choices | Where-Object { [string]$_.value -ceq "off" }).Count -eq 1) "DLSS INT8 off is the word the game reads"

# ---- every switch the launcher shows is read by the engine's sources
$repo = Split-Path -Parent $RebarAppRoot
$srcDirs = @("crates", "apps") | ForEach-Object { Join-Path $repo $_ } | Where-Object { Test-Path -LiteralPath $_ }
if ($srcDirs.Count -eq 2) {
    $files = @(foreach ($d in $srcDirs) { Get-ChildItem -LiteralPath $d -Recurse -Filter *.rs -File | Where-Object { $_.FullName -notmatch '\\tests?(\\|\.rs$)' } })
    $texts = @{}
    foreach ($f in $files) { $texts[$f.FullName] = [IO.File]::ReadAllText($f.FullName) }
    function Test-EngineReads([string]$Name) {
        $pattern = [regex]::new([regex]::Escape($Name) + '(?![A-Z0-9_])')
        foreach ($path in $texts.Keys) {
            $t = $texts[$path]
            if (-not $t.Contains($Name)) { continue }
            $isList = ([IO.Path]::GetFileName($path) -ceq "manifest.rs")   # its lists only name the switches that key the shader cache
            foreach ($line in $t.Split("`n")) {
                if (-not $pattern.IsMatch($line)) { continue }
                if ($line.TrimStart().StartsWith("//")) { continue }
                if ($isList -and $line -notmatch 'env::var|switch::') { continue }
                return $true
            }
        }
        $false
    }
    $unread = @(Get-UnreadSwitches)
    Assert-True ($unread.Count -gt 40) "the list of unread switches is there ($($unread.Count))"
    foreach ($name in $unread) { Assert-False (Test-EngineReads $name) "$name is listed as unread, but the engine reads it: take it off the list" }
    $launcherOwned = @((Get-OwnedPackCatalog).Keys)
    foreach ($row in @(Get-GameSettingRows)) {
        $key = [string]$row.key
        if ($key -notmatch '^REBAR_' -or $launcherOwned -contains $key) { continue }
        Assert-True (Test-EngineReads $key) "$key is a row on Game Settings, so the engine must read it (else list it in Get-UnreadSwitches)"
    }
} else {
    Write-Host "  (engine sources not beside the launcher: the unread-switch scan is skipped)"
}
