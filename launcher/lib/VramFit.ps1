# lib/VramFit.ps1: VRAM Fit estimator and 1-click Trim-to-Fit / Undo, ported from pure vodka v0.7.7
# (sources/vodka/launcher/src-tauri/src/budget.rs). Pure functions, ASCII only.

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

function Get-VramFitResolutionGb([string]$Resolution, [bool]$Ultrawide = $false) {
    # Interpolated against vodka's anchor points: 1080p = 1.3 GB, 1440p = 2.3 GB, 4K = 4.4 GB.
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

function Get-VramFit($Settings, $IniValues = $null, $Facts = $null) {
    # Estimates dedicated VRAM footprint (GB) against 88% usable GPU VRAM budget (vodka budget.rs).
    if ($null -eq $Facts) { $Facts = Get-CachedHardwareFacts }
    $vramGb = if ($null -ne $Facts -and $null -ne $Facts.PSObject.Properties["VramGb"]) { [double]$Facts.VramGb } else { 0.0 }
    $gpu = if ($null -ne $Facts -and $null -ne $Facts.PSObject.Properties["Gpu"]) { [string]$Facts.Gpu } else { "" }
    $usableGb = [Math]::Round($vramGb * 0.88, 2)

    $grid = if ($null -ne $Settings) { Get-GridTable $Settings } else { [ordered]@{} }
    $get = { param([string]$k) if ($grid.Contains($k)) { ([string]$grid[$k]).Trim().ToLowerInvariant() } else { "" } }
    $getIni = { param([string]$k) if ($null -ne $IniValues -and $IniValues.ContainsKey($k)) { ([string]$IniValues[$k]).Trim().ToLowerInvariant() } else { "" } }

    $console = if ($null -ne $Settings -and [string]$Settings.Console -ne "") { ([string]$Settings.Console).ToLowerInvariant() } else { "series-s" }
    $baseGb = if ($console -eq "series-x") { 5.7 } else { 5.4 }

    $res = & $get "REBAR_RESOLUTION"
    if ($res -eq "") { $res = if ($console -eq "series-x") { "2160p" } else { "1080p" } }
    $uw = (& $get "REBAR_ULTRAWIDE") -in @("1", "on", "true", "yes")
    $resGb = [Math]::Round((Get-VramFitResolutionGb $res $uw), 2)

    # Texture detail reduction saves VRAM
    $tex = & $get "REBAR_TEXTURE_DETAIL"
    $texSave = if ($tex -eq "2" -or $tex -eq "2 levels down") { -0.8 } elseif ($tex -eq "1" -or $tex -eq "1 level down") { -0.4 } else { 0.0 }
    $baseGb = [Math]::Round([Math]::Max(3.5, $baseGb + $texSave), 2)

    # Upscaler scale cost
    $up = & $get "REBAR_UPSCALER"
    $scale = & $get "REBAR_UPSCALER_SCALE"
    $upGb = 0.0
    if ($up -ne "off" -and $up -ne "0") {
        $upGb = switch ($scale) {
            "native"            { 0.45 }
            "ultra quality"     { 0.35 }
            "quality"           { 0.30 }
            "balanced"          { 0.22 }
            "ultra performance" { 0.10 }
            default             { 0.15 }
        }
    }

    # Ray Reconstruction (+0.90 GB)
    $rrOn = (& $get "REBAR_RR") -in @("1", "on", "true", "yes")
    $rrGb = if ($rrOn) { 0.90 } else { 0.0 }

    # DLSS 5 Neural Rendering (+0.80 GB)
    $nrOn = (& $getIni "neural_rendering") -in @("1", "on", "true", "yes")
    $nrGb = if ($nrOn) { 0.80 } else { 0.0 }

    # Frame Generation (2x: +0.45, 3x: +0.60, 4x-6x: +0.75)
    $fgMult = Get-FrameGenerationMultiplier (& $get "REBAR_FRAME_GENERATION")
    $xessFg = & $get "REBAR_XESS_FG"
    if ($fgMult -le 1 -and $xessFg -match '^[234]$') { $fgMult = [int]$xessFg }
    $fgGb = if ($fgMult -ge 4) { 0.75 } elseif ($fgMult -eq 3) { 0.60 } elseif ($fgMult -eq 2) { 0.45 } else { 0.0 }

    # Reflex 2 Frame Warp (+0.25 GB)
    $fwOn = (& $getIni "frame_warp") -in @("1", "on", "true", "yes")
    $fwGb = if ($fwOn) { 0.25 } else { 0.0 }

    $segments = New-Object System.Collections.Generic.List[object]
    $segments.Add([pscustomobject]@{ Id = "base"; Label = "Console ($console)"; Gb = $baseGb; Color = "#3B82F6" })
    $segments.Add([pscustomobject]@{ Id = "res"; Label = "Resolution ($res)"; Gb = $resGb; Color = "#06B6D4" })
    if ($upGb -gt 0) { $segments.Add([pscustomobject]@{ Id = "upscaler"; Label = "Upscaler"; Gb = $upGb; Color = "#8B5CF6" }) }
    if ($rrGb -gt 0) { $segments.Add([pscustomobject]@{ Id = "rr"; Label = "Ray Recon"; Gb = $rrGb; Color = "#EC4899" }) }
    if ($nrGb -gt 0) { $segments.Add([pscustomobject]@{ Id = "nr"; Label = "DLSS 5 NR"; Gb = $nrGb; Color = "#F59E0B" }) }
    if ($fgGb -gt 0) { $segments.Add([pscustomobject]@{ Id = "fg"; Label = "Frame Gen (${fgMult}x)"; Gb = $fgGb; Color = "#10B981" }) }
    if ($fwGb -gt 0) { $segments.Add([pscustomobject]@{ Id = "fw"; Label = "Frame Warp"; Gb = $fwGb; Color = "#14B8A6" }) }

    $totalGb = [Math]::Round(($baseGb + $resGb + $upGb + $rrGb + $nrGb + $fgGb + $fwGb), 2)
    $headroomGb = [Math]::Round(($usableGb - $totalGb), 2)
    $ratio = if ($usableGb -gt 0) { $totalGb / $usableGb } else { 0.0 }
    $verdict = if ($vramGb -le 0) { "unknown" }
        elseif ($ratio -le 0.85) { "fits" }
        elseif ($ratio -le 1.00) { "tight" }
        else { "over" }

    $advisories = New-Object System.Collections.Generic.List[string]
    if ($verdict -eq "over") {
        $advisories.Add(("Estimated {0:N1} GB exceeds {1:N1} GB usable VRAM (88% of {2:N0} GB). Click Trim to fit to lower VRAM cost." -f $totalGb, $usableGb, $vramGb))
    } elseif ($verdict -eq "tight") {
        $advisories.Add(("Tight VRAM fit ({0:N1} / {1:N1} GB usable). Trim to fit can add headroom against driver resets." -f $totalGb, $usableGb))
    }
    # Vodka Turing/Ampere compute advisory for transformer presets L/M
    $preset = (& $get "REBAR_DLSS_PRESET").ToUpperInvariant()
    if ($gpu -match 'RTX\s*[23]0\d\d' -and ($preset -eq "M" -or $preset -eq "L")) {
        $advisories.Add("RTX 20/30 lacks FP8 tensor cores: DLSS preset $preset runs heavier than preset K (or enable DLSS INT8).")
    }
    if ($nrOn -and $vramGb -gt 0 -and $vramGb -lt 12) {
        $advisories.Add("DLSS 5 Neural Rendering adds ~0.8 GB VRAM; best on 12 GB+ GPUs.")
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
    # Computes the minimal step-by-step trim to reach verdict == "fits" (<= 85% usable VRAM).
    # Returns @{ Changed; Steps; Console; SwitchChanges; IniChanges; Before; After }.
    $before = Get-VramFit $Settings $IniValues $Facts
    if ($before.Verdict -eq "fits" -or $before.Verdict -eq "unknown") {
        return [pscustomobject]@{ Changed = $false; Steps = @(); Console = [string]$Settings.Console; SwitchChanges = [ordered]@{}; IniChanges = [ordered]@{}; Before = $before; After = $before }
    }
    # Work on clones so we never mutate the live settings until Apply.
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

    # 1. Turn off DLSS 5 Neural Rendering
    $cur = & $measureSim
    if ($cur.Verdict -ne "fits" -and $simIni.ContainsKey("neural_rendering") -and ($simIni["neural_rendering"] -in @("1", "on", "true", "yes"))) {
        $simIni["neural_rendering"] = "off"; $iniChanges["neural_rendering"] = "off"
        $steps.Add("Turn off DLSS 5 Neural Rendering (-0.8 GB)")
    }
    # 2. Turn off Ray Reconstruction
    $cur = & $measureSim
    if ($cur.Verdict -ne "fits" -and $simGrid.Contains("REBAR_RR") -and ($simGrid["REBAR_RR"] -in @("1", "on", "true", "yes"))) {
        $simGrid["REBAR_RR"] = "0"; $switchChanges["REBAR_RR"] = "0"
        $steps.Add("Turn off DLSS Ray Reconstruction (-0.9 GB)")
    }
    # 3. Drop Series X to Series S
    $cur = & $measureSim
    if ($cur.Verdict -ne "fits" -and $simConsole -eq "series-x") {
        $simConsole = "series-s"
        $steps.Add("Switch console mode to Series S (-0.3 GB)")
    }
    # 4. Step resolution down (2160p -> 1440p -> 1080p)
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
    # 5. Step upscaler scale to performance
    $cur = & $measureSim
    if ($cur.Verdict -ne "fits") {
        $sc = if ($simGrid.Contains("REBAR_UPSCALER_SCALE")) { ([string]$simGrid["REBAR_UPSCALER_SCALE"]).ToLowerInvariant() } else { "" }
        if ($sc -in @("native", "ultra quality", "quality", "balanced")) {
            $simGrid["REBAR_UPSCALER_SCALE"] = "performance"; $switchChanges["REBAR_UPSCALER_SCALE"] = "performance"
            $steps.Add("Set upscaler scale to Performance")
        }
    }
    # 6. Lower frame generation (3x+ -> 2x -> off)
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
    # 7. Lower texture detail 1 level
    $cur = & $measureSim
    if ($cur.Verdict -ne "fits") {
        $td = if ($simGrid.Contains("REBAR_TEXTURE_DETAIL")) { ([string]$simGrid["REBAR_TEXTURE_DETAIL"]).ToLowerInvariant() } else { "0" }
        if ($td -eq "" -or $td -eq "0" -or $td -eq "full") {
            $simGrid["REBAR_TEXTURE_DETAIL"] = "1"; $switchChanges["REBAR_TEXTURE_DETAIL"] = "1"
            $steps.Add("Lower Texture detail by 1 level (-0.4 GB)")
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
    # Applies $Plan to $Settings and returns an Undo snapshot + IniChanges to persist.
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
