# lib/Performance.ps1: PresentMon A/B Performance Benchmark parser, statistics (Avg/1%/0.1% lows,
# P50/P95/P99, hitches), sparkline downsampling, A vs B delta report, and clean JSON export.
# Pure PowerShell 5.1, ASCII only.

function Get-PercentileValue([double[]]$Sorted, [double]$Pct) {
    if ($null -eq $Sorted -or $Sorted.Count -eq 0) { return 0.0 }
    if ($Sorted.Count -eq 1) { return $Sorted[0] }
    $pos = ($Pct / 100.0) * ($Sorted.Count - 1)
    $lo = [int][Math]::Floor($pos)
    $hi = [int][Math]::Ceiling($pos)
    if ($lo -eq $hi) { return $Sorted[$lo] }
    $frac = $pos - $lo
    $Sorted[$lo] + (($Sorted[$hi] - $Sorted[$lo]) * $frac)
}

function ConvertFrom-PresentMonCsv([string]$CsvText, [string]$Label = "Run") {
    $lines = @(([string]$CsvText) -split "`r?`n" | Where-Object { $_.Trim() -ne "" })
    if ($lines.Count -lt 2) { throw "PresentMon CSV has no frame rows." }
    $headers = @($lines[0] -split ',' | ForEach-Object { $_.Trim().Trim('"') })
    $ftIdx = -1
    for ($i = 0; $i -lt $headers.Count; $i++) {
        if ($headers[$i] -imatch '^(msBetweenPresents|FrameTime|msBetweenDisplayChange)$') { $ftIdx = $i; break }
    }
    if ($ftIdx -lt 0) { throw "CSV missing msBetweenPresents / FrameTime column." }

    $ci = [Globalization.CultureInfo]::InvariantCulture
    $msList = New-Object System.Collections.Generic.List[double]
    for ($r = 1; $r -lt $lines.Count; $r++) {
        $cols = @($lines[$r] -split ',')
        if ($ftIdx -ge $cols.Count) { continue }
        $v = 0.0
        if ([double]::TryParse($cols[$ftIdx].Trim().Trim('"'), [Globalization.NumberStyles]::Float, $ci, [ref]$v)) {
            if ($v -gt 0.1 -and $v -lt 5000.0) { $msList.Add($v) }
        }
    }
    if ($msList.Count -eq 0) { throw "No valid frame-time samples found in CSV." }

    $samples = $msList.ToArray()
    $totalMs = 0.0
    foreach ($x in $samples) { $totalMs += $x }
    $avgMs = $totalMs / $samples.Count
    $avgFps = if ($avgMs -gt 0) { 1000.0 / $avgMs } else { 0.0 }

    $sorted = New-Object double[] $samples.Count
    [Array]::Copy($samples, $sorted, $samples.Count)
    [Array]::Sort($sorted)

    $p50 = Get-PercentileValue $sorted 50.0
    $p95 = Get-PercentileValue $sorted 95.0
    $p99 = Get-PercentileValue $sorted 99.0
    $p999 = Get-PercentileValue $sorted 99.9
    $onePctLow = if ($p99 -gt 0) { 1000.0 / $p99 } else { 0.0 }
    $ptOnePctLow = if ($p999 -gt 0) { 1000.0 / $p999 } else { 0.0 }

    $hitchThreshold = [Math]::Max(50.0, $avgMs * 2.0)
    $hitches = 0
    foreach ($x in $samples) { if ($x -ge $hitchThreshold) { $hitches++ } }

    [pscustomobject]@{
        Label               = $Label
        Samples             = $samples.Count
        DurationSec         = [Math]::Round($totalMs / 1000.0, 2)
        AvgFps              = [Math]::Round($avgFps, 1)
        OnePercentLowFps    = [Math]::Round($onePctLow, 1)
        PointOnePercentLow  = [Math]::Round($ptOnePctLow, 1)
        AvgMs               = [Math]::Round($avgMs, 2)
        P50Ms               = [Math]::Round($p50, 2)
        P95Ms               = [Math]::Round($p95, 2)
        P99Ms               = [Math]::Round($p99, 2)
        HitchCount          = $hitches
        FrameTimesMs        = $samples
    }
}

function Compare-BenchmarkRuns($RunA, $RunB) {
    if ($null -eq $RunA -or $null -eq $RunB) { return $null }
    $fpsDelta = [Math]::Round(($RunB.AvgFps - $RunA.AvgFps), 1)
    $fpsPct = if ($RunA.AvgFps -gt 0) { [Math]::Round((($RunB.AvgFps - $RunA.AvgFps) / $RunA.AvgFps) * 100.0, 1) } else { 0.0 }
    $lowDelta = [Math]::Round(($RunB.OnePercentLowFps - $RunA.OnePercentLowFps), 1)
    $lowPct = if ($RunA.OnePercentLowFps -gt 0) { [Math]::Round((($RunB.OnePercentLowFps - $RunA.OnePercentLowFps) / $RunA.OnePercentLowFps) * 100.0, 1) } else { 0.0 }
    $hitchDelta = $RunB.HitchCount - $RunA.HitchCount
    [pscustomobject]@{
        RunA            = $RunA.Label
        RunB            = $RunB.Label
        AvgFpsDelta     = $fpsDelta
        AvgFpsDeltaPct  = $fpsPct
        OnePctLowDelta  = $lowDelta
        OnePctLowPct    = $lowPct
        HitchDelta      = $hitchDelta
        Summary         = "B vs A: Avg FPS $($fpsDelta) ($($fpsPct)%), 1% Low $($lowDelta) ($($lowPct)%), Hitches $($hitchDelta)"
    }
}

function Get-BenchmarkSparklinePoints([double[]]$FrameTimesMs, [double]$Width = 360.0, [double]$Height = 72.0, [int]$MaxBins = 120) {
    if ($null -eq $FrameTimesMs -or $FrameTimesMs.Count -eq 0) { return @() }
    $n = $FrameTimesMs.Count
    $bins = [Math]::Min($MaxBins, $n)
    $pts = New-Object System.Collections.Generic.List[object]
    $capMs = 66.7
    for ($b = 0; $b -lt $bins; $b++) {
        $start = [int][Math]::Floor(($b * $n) / [double]$bins)
        $end = [int][Math]::Max($start + 1, [Math]::Floor((($b + 1) * $n) / [double]$bins))
        $sum = 0.0; $cnt = 0
        for ($i = $start; $i -lt $end -and $i -lt $n; $i++) { $sum += $FrameTimesMs[$i]; $cnt++ }
        $ms = if ($cnt -gt 0) { $sum / $cnt } else { 16.7 }
        $x = if ($bins -gt 1) { ($b / [double]($bins - 1)) * $Width } else { 0.0 }
        $norm = [Math]::Min(1.0, [Math]::Max(0.0, $ms / $capMs))
        $y = $Height - ($norm * ($Height - 6.0)) - 3.0
        $pts.Add([pscustomobject]@{ X = [Math]::Round($x, 1); Y = [Math]::Round($y, 1) })
    }
    $pts.ToArray()
}

function Export-BenchmarkComparisonJson($RunA, $RunB, [string]$OutPath) {
    $strip = {
        param($r)
        if ($null -eq $r) { return $null }
        [ordered]@{
            Label = $r.Label; Samples = $r.Samples; DurationSec = $r.DurationSec
            AvgFps = $r.AvgFps; OnePercentLowFps = $r.OnePercentLowFps; PointOnePercentLow = $r.PointOnePercentLow
            AvgMs = $r.AvgMs; P50Ms = $r.P50Ms; P95Ms = $r.P95Ms; P99Ms = $r.P99Ms; HitchCount = $r.HitchCount
        }
    }
    $payload = [ordered]@{
        GeneratedAt = (Get-Date).ToString("o")
        RebarVersion = (Get-RebarVersion)
        RunA = (& $strip $RunA)
        RunB = (& $strip $RunB)
        Delta = (Compare-BenchmarkRuns $RunA $RunB)
    }
    Write-JsonFile $payload $OutPath
    $OutPath
}

function Update-BenchmarkUi($App) {
    $e = $App.El
    $runA = if ($App.ContainsKey("BenchRunA")) { $App["BenchRunA"] } else { $null }
    $runB = if ($App.ContainsKey("BenchRunB")) { $App["BenchRunB"] } else { $null }
    if ($e.ContainsKey("BenchSummaryA")) {
        $e.BenchSummaryA.Text = if ($null -ne $runA) { "Run A ($($runA.Label)): Avg $($runA.AvgFps) FPS | 1% Low $($runA.OnePercentLowFps) | 0.1% $($runA.PointOnePercentLow) | P99 $($runA.P99Ms) ms | Hitches $($runA.HitchCount)" } else { "Run A: not loaded (import a PresentMon CSV)" }
    }
    if ($e.ContainsKey("BenchSummaryB")) {
        $e.BenchSummaryB.Text = if ($null -ne $runB) { "Run B ($($runB.Label)): Avg $($runB.AvgFps) FPS | 1% Low $($runB.OnePercentLowFps) | 0.1% $($runB.PointOnePercentLow) | P99 $($runB.P99Ms) ms | Hitches $($runB.HitchCount)" } else { "Run B: not loaded (import a second PresentMon CSV to compare)" }
    }
    if ($e.ContainsKey("BenchDeltaText")) {
        $d = Compare-BenchmarkRuns $runA $runB
        $e.BenchDeltaText.Text = if ($null -ne $d) { $d.Summary } else { "Load both Run A and Run B to compute A vs B delta." }
    }
    if ($e.ContainsKey("BenchSparkCanvas")) {
        $canvas = $e.BenchSparkCanvas
        $canvas.Children.Clear()
        $drawLine = {
            param($run, [string]$brushKey)
            if ($null -eq $run) { return }
            $pl = New-Object System.Windows.Shapes.Polyline
            $pl.Stroke = Get-UiBrush $App $brushKey
            $pl.StrokeThickness = 1.8
            $pts = New-Object System.Windows.Media.PointCollection
            foreach ($p in @(Get-BenchmarkSparklinePoints $run.FrameTimesMs 520 74 120)) {
                [void]$pts.Add((New-Object System.Windows.Point($p.X, $p.Y)))
            }
            $pl.Points = $pts
            [void]$canvas.Children.Add($pl)
        }
        & $drawLine $runA "Teal"
        & $drawLine $runB "Pink"
    }
}

function Invoke-UiBenchImport($App, $Control, $Info) {
    $slot = if ([string]$Control.Tag -eq "B") { "B" } else { "A" }
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Title = "Import PresentMon CSV for Run $slot"
    $dlg.Filter = "PresentMon CSV (*.csv)|*.csv|All files (*.*)|*.*"
    if ($dlg.ShowDialog($App.Window) -ne $true) { return }
    try {
        $csv = [IO.File]::ReadAllText($dlg.FileName, [System.Text.Encoding]::UTF8)
        $run = ConvertFrom-PresentMonCsv $csv ([IO.Path]::GetFileNameWithoutExtension($dlg.FileName))
        $App["BenchRun$slot"] = $run
        Update-BenchmarkUi $App
        Set-Status $App "Imported Run $slot ($($run.Samples) frames, Avg $($run.AvgFps) FPS)." "ok"
    } catch {
        Set-Status $App "PresentMon import failed: $($_.Exception.Message)" "bad"
    }
}

function Invoke-UiBenchExportJson($App, $Control, $Info) {
    $runA = if ($App.ContainsKey("BenchRunA")) { $App["BenchRunA"] } else { $null }
    $runB = if ($App.ContainsKey("BenchRunB")) { $App["BenchRunB"] } else { $null }
    if ($null -eq $runA -and $null -eq $runB) { Set-Status $App "Import at least one PresentMon CSV first." "warn"; return }
    $dlg = New-Object Microsoft.Win32.SaveFileDialog
    $dlg.Title = "Export Benchmark JSON"
    $dlg.Filter = "JSON (*.json)|*.json"
    $dlg.FileName = "rebar-benchmark-" + (Get-Date).ToString("yyyyMMdd-HHmmss") + ".json"
    if ($dlg.ShowDialog($App.Window) -ne $true) { return }
    try {
        [void](Export-BenchmarkComparisonJson $runA $runB $dlg.FileName)
        Set-Status $App "Exported benchmark report to $($dlg.FileName)." "ok"
    } catch {
        Set-Status $App "Export failed: $($_.Exception.Message)" "bad"
    }
}
