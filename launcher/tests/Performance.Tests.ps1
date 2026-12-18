# tests/Performance.Tests.ps1: PresentMon CSV parser, percentiles, hitch detection,
# A vs B delta math, sparkline downsampling, and JSON export.

$csvA = @"
Application,ProcessID,TimeInSeconds,msBetweenPresents
rebar.exe,1234,0.016,16.67
rebar.exe,1234,0.033,16.67
rebar.exe,1234,0.050,16.67
rebar.exe,1234,0.110,60.00
rebar.exe,1234,0.127,16.67
"@

$csvB = @"
Application,ProcessID,TimeInSeconds,msBetweenPresents
rebar.exe,1234,0.010,10.00
rebar.exe,1234,0.020,10.00
rebar.exe,1234,0.030,10.00
rebar.exe,1234,0.040,10.00
rebar.exe,1234,0.050,10.00
"@

$runA = ConvertFrom-PresentMonCsv $csvA "Baseline"
$runB = ConvertFrom-PresentMonCsv $csvB "Tuned"

Assert-Equal 5 $runA.Samples "Run A has 5 samples"
Assert-Equal 1 $runA.HitchCount "Run A detects the 60ms hitch"
Assert-Equal 100.0 $runB.AvgFps "Run B 10ms frames = 100.0 FPS"
Assert-Equal 0 $runB.HitchCount "Run B has 0 hitches"

$delta = Compare-BenchmarkRuns $runA $runB
Assert-True ($delta.AvgFpsDelta -gt 0) "Run B is faster than Run A"
Assert-Equal -1 $delta.HitchDelta "Run B reduced hitches by 1"
Assert-True ($delta.Summary -match 'B vs A:') "delta summary formatted cleanly"

$pts = @(Get-BenchmarkSparklinePoints $runA.FrameTimesMs 400 70 10)
Assert-Equal 5 $pts.Count "sparkline returns 5 points for 5 frames"

$tmp = New-TempDir "bench"
$out = [IO.Path]::Combine($tmp, "report.json")
[void](Export-BenchmarkComparisonJson $runA $runB $out)
Assert-True ([IO.File]::Exists($out)) "benchmark JSON exported"
$json = Read-JsonFile $out
Assert-Equal "Baseline" $json.RunA.Label "exported JSON preserves RunA label"
Assert-Equal "Tuned" $json.RunB.Label "exported JSON preserves RunB label"
