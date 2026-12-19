# tests/VramFit.Tests.ps1: VRAM Fit estimator and 1-click Trim-to-Fit / Undo (vodka budget.rs port).

$rtx5080 = [pscustomobject]@{ Gpu = "NVIDIA GeForce RTX 5080"; VramGb = 16.0; RamGb = 64.0; Cores = 16 }
$rtx3070 = [pscustomobject]@{ Gpu = "NVIDIA GeForce RTX 3070"; VramGb = 8.0; RamGb = 32.0; Cores = 8 }

# 1. Series S 1080p fits comfortably on 16 GB RTX 5080
$s1 = New-RebarSettings
$s1.Console = "series-s"
Set-SwitchValue $s1 "REBAR_RESOLUTION" "1080p"
$f1 = Get-VramFit $s1 @{} $rtx5080
Assert-Equal "fits" $f1.Verdict "Series S 1080p fits on 16 GB"
Assert-Equal 14.44 $f1.UsableGb "16 GB keeps a 1600 MiB reserve, 14.44 GB usable"
Assert-False $f1.CanTrim "no trim offered when verdict is fits"
Assert-True ($f1.TotalGb -gt 5.0 -and $f1.TotalGb -lt 8.0) "Series S 1080p estimate stays near the calibrated Series S pool"

# 2. DLSS 5 Neural Rendering (+0.80), RR (+0.90), FG 4x (+0.75), Frame Warp (+0.25) all add to segments
$s2 = New-RebarSettings
$s2.Console = "series-x"
Set-SwitchValue $s2 "REBAR_RESOLUTION" "2160p"
Set-SwitchValue $s2 "REBAR_RR" "1"
Set-SwitchValue $s2 "REBAR_FRAME_GENERATION" "4x"
Set-SwitchValue $s2 "REBAR_DLSS_PRESET" "M"
$ini2 = @{ neural_rendering = "on"; frame_warp = "on" }
$f2 = Get-VramFit $s2 $ini2 $rtx3070
Assert-Equal "over" $f2.Verdict "Series X 4K + RR + DLSS 5 NR + 4x FG + Frame Warp exceeds 8 GB"
Assert-True $f2.CanTrim "over budget offers Trim to fit"
$segIds = @($f2.Segments | ForEach-Object { [string]$_.Id })
Assert-True ($segIds -contains "rr" -and $segIds -contains "nr" -and $segIds -contains "fg" -and $segIds -contains "fw") "all active VRAM segments are itemized"
Assert-True ((@($f2.Advisories) -join " ") -match 'FP8') "RTX 30 with preset M surfaces the Turing/Ampere compute advisory"

# 3. Trim to fit + Undo round-trip restores every setting cleanly
$plan = Get-VramTrimPlan $s2 $ini2 $rtx3070
Assert-True $plan.Changed "trim plan finds concrete steps on over-budget 8 GB config"
Assert-True ($plan.After.TotalGb -lt $plan.Before.TotalGb) "trimmed config uses less VRAM"
$undo = Invoke-VramTrim $s2 $ini2 $plan
Assert-True ($s2.Console -eq "series-s" -or (Get-SwitchValue $s2 "REBAR_RR") -eq "0") "trim lowers Series X cost or turns Ray Reconstruction off"
Assert-Equal "0" (Get-SwitchValue $s2 "REBAR_RR") "trim disabled Ray Reconstruction"
Assert-Equal "off" $undo.AppliedIni["neural_rendering"] "trim disabled DLSS 5 Neural Rendering"

$restoredIni = Undo-VramTrim $s2 $undo
Assert-Equal "series-x" $s2.Console "undo restores Series X"
Assert-Equal "1" (Get-SwitchValue $s2 "REBAR_RR") "undo restores Ray Reconstruction"
Assert-Equal "on" $restoredIni["neural_rendering"] "undo restores neural_rendering ini value"

# 4. Unknown GPU VRAM reports unknown verdict
$fUnk = Get-VramFit $s1 @{} ([pscustomobject]@{ Gpu = ""; VramGb = 0.0 })
Assert-Equal "unknown" $fUnk.Verdict "0 VRAM reports unknown verdict"
