# lib/VramFit.ps1: VRAM Fit estimator and 1-click Trim-to-Fit / Undo, using vodka 0.8's
# calibrated launcher/src/vram-model.json (the same model the in-game advisor includes).
# Pure functions, ASCII only.

function ConvertTo-VramRound([double]$Value) {
    # Half away from zero, matching Rust f64::round.
    if ($Value -ge 0) { return [int][Math]::Floor($Value + 0.5) }
    return -[int][Math]::Floor((-$Value) + 0.5)
}

function Limit-VramValue([double]$Value, [double]$Low, [double]$High) {
    [Math]::Max($Low, [Math]::Min($Value, $High))
}

function Get-VramModel {
    $held = Get-Variable -Name RebarVramModel -Scope Script -ErrorAction SilentlyContinue
    if ($null -ne $held -and $null -ne $held.Value) { return $held.Value }
    $lib = $PSScriptRoot
    if ([string]$lib -eq "") { $lib = Split-Path -Parent $MyInvocation.MyCommand.Path }
    $path = Join-Path (Split-Path -Parent $lib) "src\vram-model.json"
    if (-not [IO.File]::Exists($path)) { throw "VRAM model file is missing: $path" }
    $model = ([IO.File]::ReadAllText($path) | ConvertFrom-Json)
    Set-Variable -Name RebarVramModel -Scope Script -Value $model
    $model
}

function Get-VramFitResolutionPixels([string]$Resolution) {
    $r = ([string]$Resolution).Trim().ToLowerInvariant()
    switch ($r) {
        "2160p" { return 3840 * 2160 }
        "4k"    { return 3840 * 2160 }
        "1440p" { return 2560 * 1440 }
        "1080p" { return 1920 * 1080 }
        "936p"  { return 1664 * 936 }
        "720p"  { return 1280 * 720 }
    }
    if ($r -match '^(\d+)x(\d+)$') {
        $w = [int]$Matches[1]; $h = [int]$Matches[2]
        if ($w -gt 0 -and $h -gt 0) { return $w * $h }
    }
    1920 * 1080
}

function ConvertTo-VramResolution([string]$Resolution, [string]$Console, [bool]$Ultrawide) {
    $r = ([string]$Resolution).Trim().ToLowerInvariant()
    switch ($r) {
        "2160p" { return "3840x2160" }
        "4k"    { return "3840x2160" }
        "1440p" { return "2560x1440" }
        "1080p" { return "1920x1080" }
        "936p"  { return "1664x936" }
        "720p"  { return "1280x720" }
    }
    if ($r -match '^\d+x\d+$') { return $r }
    if ($Ultrawide -and (Get-Command -Name Get-PrimaryDisplaySize -CommandType Function -ErrorAction SilentlyContinue)) {
        $native = [string](Get-PrimaryDisplaySize)
        if ($native -ne "") { return $native }
    }
    if ($Console -eq "series-x" -or $Console -eq "ps5-pro") { return "3840x2160" }
    "1920x1080"
}

function Get-VramFitResolutionGb([string]$Resolution, [bool]$Ultrawide = $false) {
    # Kept for callers that still ask for a resolution-only figure; the live estimator uses vram-model.json.
    $px = [double](Get-VramFitResolutionPixels $Resolution)
    if ($Ultrawide -and $px -le (2560 * 1440)) { $px = [Math]::Max($px, 3440 * 1440) }
    $p1080 = [double](1920 * 1080)
    $p1440 = [double](2560 * 1440)
    $p2160 = [double](3840 * 2160)
    if ($px -le $p1080) {
        return [Math]::Max(0.7, 1.3 * ($px / $p1080))
    } elseif ($px -le $p1440) {
        $t = ($px - $p1080) / ($p1440 - $p1080)
        return 1.3 + $t * (2.3 - 1.3)
    } else {
        $t = [Math]::Min(1.5, ($px - $p1440) / ($p2160 - $p1440))
        return 2.3 + $t * (4.4 - 2.3)
    }
}

function Get-VramScalePair($Model, [string]$Mode) {
    $scales = $Model.scales
    $prop = $scales.PSObject.Properties[$Mode]
    if ($null -eq $prop) { return $null }
    @($prop.Value)
}

function Get-VramFit($Settings, $IniValues = $null, $Facts = $null) {
    # Estimates dedicated VRAM from vodka 0.8's vram-model.json.
    if ($null -eq $Facts) { $Facts = Get-CachedHardwareFacts }
    $m = Get-VramModel
    $vramGb = if ($null -ne $Facts -and $null -ne $Facts.PSObject.Properties["VramGb"]) { [double]$Facts.VramGb } else { 0.0 }
    $gpu = if ($null -ne $Facts -and $null -ne $Facts.PSObject.Properties["Gpu"]) { [string]$Facts.Gpu } else { "" }
    $totalMib = if ($vramGb -gt 0) { [Math]::Round($vramGb * 1024.0, 0) } else { 0 }
    $reserve = Limit-VramValue ([Math]::Floor($totalMib * [double]$m.reserve_percent / 100.0)) ([double]$m.reserve_min) ([double]$m.reserve_max)
    $budgetMib = if ($totalMib -gt 0) { [Math]::Max(0, $totalMib - $reserve) } else { 0 }
    $usableGb = [Math]::Round(($budgetMib / 1024.0), 2)

    $grid = if ($null -ne $Settings) { Get-GridTable $Settings } else { [ordered]@{} }
    $get = { param([string]$k) if ($grid.Contains($k)) { ([string]$grid[$k]).Trim().ToLowerInvariant() } else { "" } }
    $getIni = { param([string]$k) if ($null -ne $IniValues -and $IniValues.ContainsKey($k)) { ([string]$IniValues[$k]).Trim().ToLowerInvariant() } else { "" } }

    $consoleRaw = if ($null -ne $Settings -and [string]$Settings.Console -ne "") { ([string]$Settings.Console).ToLowerInvariant() } else { "series-s" }
    $console = if ($consoleRaw -eq "ps5-pro") { "series-x" } else { $consoleRaw }
    $x = $console -eq "series-x"
    $tier = if ($budgetMib -gt 0 -and $budgetMib -lt [double]$m.split) { 0 } elseif ($budgetMib -ge [double]$m.split) { 1 } else { 0 }
    $nvidia = $gpu -match 'NVIDIA|GeForce|RTX|Quadro'
    $amd = $gpu -match 'AMD|Radeon'

    $res = ConvertTo-VramResolution (& $get "REBAR_RESOLUTION") $consoleRaw ((& $get "REBAR_ULTRAWIDE") -in @("1", "on", "true", "yes"))
    $up = & $get "REBAR_UPSCALER"
    $enabled = $up -notin @("off", "0", "the game's own")
    $dlss = $nvidia -and ($up -in @("", "default", "dlss", "1") -or $up -like "dlss*")
    $rrOn = (& $get "REBAR_RR") -in @("1", "on", "true", "yes")
    $rr = $dlss -and $rrOn
    $mode = & $get "REBAR_UPSCALER_SCALE"
    if ($mode -match '^([a-z ]+)') { $mode = $Matches[1].Trim() }
    if ($mode -eq "" -or $mode -eq "default" -or $mode -eq "auto") {
        $mode = if ($x) { "performance" } else { "quality" }
    }
    if ($mode -eq "native" -and -not $x -and -not ($nvidia -and $dlss)) { $mode = "quality" }
    $pair = Get-VramScalePair $m $mode
    $defaultMode = if ($x) { "performance" } else { "quality" }
    $defaultPair = Get-VramScalePair $m $defaultMode
    $scale = if ($enabled -and $null -ne $pair -and [double]$pair[0] -gt 0 -and [double]$pair[1] -ge [double]$pair[0]) {
        [double]$pair[0] / [double]$pair[1]
    } elseif ($null -ne $defaultPair) {
        [double]$defaultPair[0] / [double]$defaultPair[1]
    } else { 0.5 }

    $wh = $res.Split("x")
    $w = 0; $h = 0
    if ($wh.Count -ge 2) { [void][int]::TryParse($wh[0], [ref]$w); [void][int]::TryParse($wh[1], [ref]$h) }
    $pixels = if ($w -gt 0 -and $h -gt 0 -and $w -le 65535 -and $h -le 65535) { $w * $h } else { [int]$m.output_pixels }
    $out = $pixels / 1e6
    $delta = $out - ([double]$m.output_pixels / 1e6)
    $output = Limit-VramValue (ConvertTo-VramRound ($delta * [double]$m.output_rate)) ([double]$m.output_min) ([double]$m.output_max)
    $internal = Limit-VramValue (ConvertTo-VramRound ((($out * $scale * $scale) - ([double]$m.internal_pixels / 1e6)) * [double]$m.internal_rate)) ([double]$m.internal_min) ([double]$m.internal_max)

    $pool = if ($x) { @($m.series_x) } else { @($m.series_s) }
    $base = [double]$pool[$tier] + [Math]::Min($output, 0) + [Math]::Min($internal, 0)
    if ($amd) { $base += [double](@($m.amd)[$tier]) }
    $tex = & $get "REBAR_TEXTURE_DETAIL"
    if ($tex -eq "1" -or $tex -eq "1 level down") { $base -= [double](@($m.texture_one)[$tier]) }
    if ($tex -eq "2" -or $tex -eq "2 levels down") { $base -= [double](@($m.texture_two)[$tier]) }

    $bvh = & $getIni "bvh_quality"
    $veh = & $getIni "vehicle_max_texture_quality"
    $proDetail = $x -and $bvh -eq "ultra" -and $veh -eq "ultra"

    $segments = New-Object System.Collections.Generic.List[object]
    $estimate = 0.0
    $add = {
        param([string]$Id, [string]$Label, [double]$Cost, [string]$Color)
        if ($Cost -le 0) { return }
        $script:vramEstimate = [double]$script:vramEstimate + $Cost
        $segments.Add([pscustomobject]@{ Id = $Id; Label = $Label; Gb = [Math]::Round(($Cost / 1024.0), 2); Color = $Color })
    }
    Set-Variable -Name vramEstimate -Scope Script -Value 0.0
    & $add "base" $(if ($x) { "Series X" } else { "Series S" }) $base "#3B82F6"
    if ($proDetail) { & $add "pro" "PS5 Pro detail" ([double](@($m.pro)[$tier])) "#6366F1" }
    & $add "res" "Resolution ($res)" $output "#06B6D4"
    & $add "upscaler" "Upscaler mode" $internal "#8B5CF6"
    $extra = [Math]::Max(0, (ConvertTo-VramRound ($delta * [double]$m.feature_rate)))
    $int8 = & $get "REBAR_DLSS_INT8"
    if ($rr) {
        $rrCost = [double](@($m.rr)[$tier])
        if ($int8 -ne "" -and $int8 -notin @("0", "off", "false", "no")) { $rrCost -= [double]$m.int8_discount }
        & $add "rr" "Ray Recon" ($rrCost + $extra) "#EC4899"
    }
    $nrOn = (& $getIni "neural_rendering") -in @("1", "on", "true", "yes")
    if ($nvidia -and $enabled -and $nrOn) {
        $nrScale = & $getIni "neural_rendering_scale"
        $nr = if ($nrScale -in @("25%", "50%", "75%")) { [int]($nrScale.TrimEnd("%")) / 100.0 } else { 1.0 }
        $work = $pixels * $nr * $nr
        # More than one pass needs more than 8 GB; a card with 8 GB runs one pass whatever is saved.
        $passes = 1
        if ($vramGb -gt 8) {
            $passText = & $getIni "neural_rendering_passes"
            if ($passText -eq "2x") { $passes = 2 } elseif ($passText -eq "3x") { $passes = 3 }
        }
        $ping = if ($passes -gt 1) { [Math]::Ceiling($work * 4 / 1MB) } else { 0 }
        $nrCost = $passes * ([double]$m.neural_base + (ConvertTo-VramRound ([double]$m.neural_rate * ($work / [double]$m.output_pixels)))) + $ping
        & $add "nr" "DLSS 5 NR" $nrCost "#F59E0B"
    }
    $fgMult = Get-FrameGenerationMultiplier (& $get "REBAR_FRAME_GENERATION")
    $xessFg = & $get "REBAR_XESS_FG"
    if ($fgMult -le 1 -and $xessFg -match '^[234]$') { $fgMult = [int]$xessFg }
    $fgGen = & $get "REBAR_FRAME_GENERATOR"
    $fallback = (-not $nvidia) -and ($fgGen -eq "dlss" -or $fgGen -eq "1")
    if ($fallback -and $fgMult -ge 3) { $fgMult = 2 }
    $fgIdx = if ($fgMult -eq 2) { 0 } elseif ($fgMult -eq 3) { 1 } elseif ($fgMult -ge 4) { 2 } else { -1 }
    $fgCost = if ($enabled -and $fgIdx -ge 0) { [double](@($m.fg)[$fgIdx]) } else { 0 }
    $alternate = $fallback -or ($fgGen -in @("fsr", "xess", "2", "3", "5"))
    if ($fgCost -gt 0) {
        if ($alternate) { $fgCost += [double]$m.alternate_generator }
        & $add "fg" ("Frame Gen ({0}x)" -f $fgMult) ($fgCost + $extra) "#10B981"
    }
    $fwOn = (& $getIni "frame_warp") -in @("1", "on", "true", "yes")
    if ($nvidia -and $enabled -and $fwOn -and -not ($fgCost -gt 0 -and $alternate)) {
        $warp = if ($fgCost -gt 0) { [double]$m.warp_with_fg } else { [double]$m.warp }
        $warp += [Math]::Max(0, (ConvertTo-VramRound ($delta * [double]$m.warp_rate)))
        & $add "fw" "Frame Warp" $warp "#14B8A6"
    }
    $estimate = [double]$script:vramEstimate
    $totalGb = [Math]::Round(($estimate / 1024.0), 2)
    $headroomGb = [Math]::Round(($usableGb - $totalGb), 2)
    $ratio = if ($usableGb -gt 0) { $totalGb / $usableGb } else { 0.0 }
    $over = $budgetMib -gt 0 -and $estimate -ge ($budgetMib + [double]$m.over)
    $tight = $budgetMib -gt 0 -and ($estimate + [Math]::Max([Math]::Floor($budgetMib / [double]$m.margin_divisor), [double]$m.margin_min)) -ge $budgetMib
    $preset = (& $get "REBAR_DLSS_PRESET").ToUpperInvariant()
    $compute = $budgetMib -gt 0 -and $dlss -and ($gpu -match 'RTX\s*[23]0\d\d') -and ($preset -eq "M" -or $preset -eq "L")
    $verdict = if ($vramGb -le 0) { "unknown" } elseif ($over) { "over" } elseif ($tight -or ($compute -and -not $rr)) { "tight" } else { "fits" }

    $advisories = New-Object System.Collections.Generic.List[string]
    if ($verdict -eq "over") {
        $advisories.Add(("Estimated {0:N1} GB exceeds {1:N1} GB usable VRAM ({2:N0} GB GPU). Click Trim to fit to lower VRAM cost." -f $totalGb, $usableGb, $vramGb))
    } elseif ($verdict -eq "tight") {
        $advisories.Add(("Tight VRAM fit ({0:N1} / {1:N1} GB usable). Trim to fit can add headroom against driver resets." -f $totalGb, $usableGb))
    }
    if ($compute) {
        $advisories.Add("RTX 20/30 lacks FP8 tensor cores: DLSS preset $preset runs heavier than preset K (or enable DLSS INT8).")
    }
    if ($nrOn -and $vramGb -gt 0 -and $vramGb -lt 12) {
        $advisories.Add("DLSS 5 Neural Rendering adds extra VRAM; best on 12 GB+ GPUs.")
    }

    [pscustomobject]@{
        VramGb     = $vramGb
        UsableGb   = $usableGb
        TotalGb    = $totalGb
        HeadroomGb = $headroomGb
        Ratio      = [Math]::Round($ratio, 3)
        Verdict    = $verdict
        Segments   = $segments.ToArray()
        Advisories = $advisories.ToArray()
        CanTrim    = ($verdict -eq "over" -or $verdict -eq "tight")
    }
}

function Get-VramTrimPlan($Settings, $IniValues = $null, $Facts = $null) {
    # Computes the minimal step-by-step trim to reach verdict == "fits".
    # Returns @{ Changed; Steps; Console; SwitchChanges; IniChanges; Before; After }.
    $before = Get-VramFit $Settings $IniValues $Facts
    if ($before.Verdict -eq "fits" -or $before.Verdict -eq "unknown") {
        return [pscustomobject]@{ Changed = $false; Steps = @(); Console = [string]$Settings.Console; SwitchChanges = [ordered]@{}; IniChanges = [ordered]@{}; Before = $before; After = $before }
    }
    $simConsole = [string]$Settings.Console
    $simGrid = Get-GridTable $Settings
    $simIni = @{}
    if ($null -ne $IniValues) { foreach ($k in @($IniValues.Keys)) { $simIni[$k] = [string]$IniValues[$k] } }

    $switchChanges = [ordered]@{}
    $iniChanges = [ordered]@{}
    $steps = New-Object System.Collections.Generic.List[string]

    $measureSim = {
        $fakeSettings = [ordered]@{ Console = $simConsole; Switches = @(ConvertTo-SwitchRows $simGrid) }
        Get-VramFit $fakeSettings $simIni $Facts
    }

    $cur = & $measureSim
    if ($cur.Verdict -ne "fits" -and $simIni.ContainsKey("neural_rendering") -and ($simIni["neural_rendering"] -in @("1", "on", "true", "yes"))) {
        $simIni["neural_rendering"] = "off"; $iniChanges["neural_rendering"] = "off"
        $steps.Add("Turn off DLSS 5 Neural Rendering")
    }
    $cur = & $measureSim
    if ($cur.Verdict -ne "fits" -and $simGrid.Contains("REBAR_RR") -and ($simGrid["REBAR_RR"] -in @("1", "on", "true", "yes"))) {
        $simGrid["REBAR_RR"] = "0"; $switchChanges["REBAR_RR"] = "0"
        $steps.Add("Turn off DLSS Ray Reconstruction")
    }
    $cur = & $measureSim
    if ($cur.Verdict -ne "fits" -and $simIni.ContainsKey("frame_warp") -and ($simIni["frame_warp"] -in @("1", "on", "true", "yes"))) {
        $simIni["frame_warp"] = "off"; $iniChanges["frame_warp"] = "off"
        $steps.Add("Turn off Reflex 2 Frame Warp")
    }
    $cur = & $measureSim
    if ($cur.Verdict -ne "fits" -and ($simConsole -eq "series-x" -or $simConsole -eq "ps5-pro")) {
        $simConsole = "series-s"
        $steps.Add("Switch console mode to Series S")
    }
    $cur = & $measureSim
    if ($cur.Verdict -ne "fits") {
        $r = if ($simGrid.Contains("REBAR_RESOLUTION")) { ([string]$simGrid["REBAR_RESOLUTION"]).ToLowerInvariant() } else { "" }
        if ($r -eq "" -or $r -eq "2160p" -or $r -eq "4k" -or $r -eq "3840x2160") {
            $simGrid["REBAR_RESOLUTION"] = "1440p"; $switchChanges["REBAR_RESOLUTION"] = "1440p"
            $steps.Add("Lower resolution to 1440p")
            $cur = & $measureSim
        }
        if ($cur.Verdict -ne "fits") {
            $r2 = ([string]$simGrid["REBAR_RESOLUTION"]).ToLowerInvariant()
            if ($r2 -ne "1080p" -and $r2 -ne "936p" -and $r2 -ne "720p") {
                $simGrid["REBAR_RESOLUTION"] = "1080p"; $switchChanges["REBAR_RESOLUTION"] = "1080p"
                $steps.Add("Lower resolution to 1080p")
            }
        }
    }
    $cur = & $measureSim
    if ($cur.Verdict -ne "fits") {
        $sc = if ($simGrid.Contains("REBAR_UPSCALER_SCALE")) { ([string]$simGrid["REBAR_UPSCALER_SCALE"]).ToLowerInvariant() } else { "" }
        if ($sc -in @("native", "ultra quality", "quality", "balanced")) {
            $simGrid["REBAR_UPSCALER_SCALE"] = "performance"; $switchChanges["REBAR_UPSCALER_SCALE"] = "performance"
            $steps.Add("Set upscaler scale to Performance")
        }
    }
    $cur = & $measureSim
    if ($cur.Verdict -ne "fits") {
        $fm = if ($simGrid.Contains("REBAR_FRAME_GENERATION")) { Get-FrameGenerationMultiplier ([string]$simGrid["REBAR_FRAME_GENERATION"]) } else { 1 }
        if ($fm -gt 2) {
            $simGrid["REBAR_FRAME_GENERATION"] = "2x"; $switchChanges["REBAR_FRAME_GENERATION"] = "2x"
            $steps.Add("Lower Frame Generation to 2x")
            $cur = & $measureSim
        }
        if ($cur.Verdict -ne "fits" -and $fm -ge 2) {
            $simGrid["REBAR_FRAME_GENERATION"] = "off"; $switchChanges["REBAR_FRAME_GENERATION"] = "off"
            $steps.Add("Turn off Frame Generation")
        }
    }
    $cur = & $measureSim
    if ($cur.Verdict -ne "fits") {
        $td = if ($simGrid.Contains("REBAR_TEXTURE_DETAIL")) { ([string]$simGrid["REBAR_TEXTURE_DETAIL"]).ToLowerInvariant() } else { "0" }
        if ($td -eq "" -or $td -eq "0" -or $td -eq "full") {
            $simGrid["REBAR_TEXTURE_DETAIL"] = "1"; $switchChanges["REBAR_TEXTURE_DETAIL"] = "1"
            $steps.Add("Lower Texture detail by 1 level")
        }
    }

    $after = & $measureSim
    $changed = ($steps.Count -gt 0)
    [pscustomobject]@{
        Changed       = $changed
        Steps         = $steps.ToArray()
        Console       = $simConsole
        SwitchChanges = $switchChanges
        IniChanges    = $iniChanges
        Before        = $before
        After         = $after
    }
}

function Invoke-VramTrim($Settings, $IniValues, $Plan) {
    $prevGrid = Get-GridTable $Settings
    $undoSwitches = [ordered]@{}
    foreach ($k in @($Plan.SwitchChanges.Keys)) {
        $undoSwitches[$k] = if ($prevGrid.Contains($k)) { [string]$prevGrid[$k] } else { "" }
        Set-SwitchValue $Settings $k ([string]$Plan.SwitchChanges[$k])
    }
    $prevConsole = [string]$Settings.Console
    if ($Plan.Console -ne $prevConsole) { $Settings.Console = [string]$Plan.Console }
    $undoIni = [ordered]@{}
    foreach ($k in @($Plan.IniChanges.Keys)) {
        $undoIni[$k] = if ($null -ne $IniValues -and $IniValues.ContainsKey($k)) { [string]$IniValues[$k] } else { "" }
    }
    [pscustomobject]@{
        Console       = $prevConsole
        SwitchChanges = $undoSwitches
        IniChanges    = $undoIni
        AppliedIni    = $Plan.IniChanges
    }
}

function Undo-VramTrim($Settings, $UndoSnapshot) {
    if ($null -eq $UndoSnapshot) { return [ordered]@{} }
    if ([string]$UndoSnapshot.Console -ne "") { $Settings.Console = [string]$UndoSnapshot.Console }
    foreach ($k in @($UndoSnapshot.SwitchChanges.Keys)) {
        Set-SwitchValue $Settings $k ([string]$UndoSnapshot.SwitchChanges[$k])
    }
    $UndoSnapshot.IniChanges
}
