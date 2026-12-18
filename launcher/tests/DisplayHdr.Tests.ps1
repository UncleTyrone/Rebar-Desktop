# tests/DisplayHdr.Tests.ps1: DisplayConfig monitor probe, upscaler resolution preview,
# RTX 5000 Ada guard, SHA-256 cache, and MSVC/CPU toolchain checks.

# Upscaler resolution preview math
$p1 = Get-UpscalerResolutionPreview 3840 2160 "dlss" "quality" ""
Assert-Equal 2560 $p1.InputWidth "4K DLSS Quality input width is 2560"
Assert-Equal 1440 $p1.InputHeight "4K DLSS Quality input height is 1440"
Assert-Equal 67 $p1.ScalePercent "DLSS Quality is 67%"
Assert-True ($p1.Label -match '2560x1440.*3840x2160') "label formats Render -> Output cleanly"

$p2 = Get-UpscalerResolutionPreview 2560 1440 "off" "quality" ""
Assert-Equal 2560 $p2.InputWidth "upscaler off keeps native width"
Assert-Equal 100 $p2.ScalePercent "upscaler off is 100%"

$p3 = Get-UpscalerResolutionPreview 3840 2160 "fsr" "performance" ""
Assert-Equal 1920 $p3.InputWidth "4K Performance is 1920"
Assert-Equal 1080 $p3.InputHeight "4K Performance height is 1080"

$p4 = Get-UpscalerResolutionPreview 2560 1440 "dlss" "quality" "75"
Assert-Equal 1920 $p4.InputWidth "explicit 75% render scale overrides preset"

# Monitor enumeration returns at least 1 monitor
$mons = @(Get-DisplayMonitors)
Assert-True ($mons.Count -ge 1) "at least one display monitor detected"
Assert-True ($mons[0].Width -gt 0 -and $mons[0].Height -gt 0) "primary display has valid dimensions"

# RTX 50 vs RTX 5000 Ada workstation guard
Assert-True (Test-GpuIsBlackwellRtx50 "NVIDIA GeForce RTX 5080") "RTX 5080 is Blackwell"
Assert-True (Test-GpuIsBlackwellRtx50 "NVIDIA GeForce RTX 5090") "RTX 5090 is Blackwell"
Assert-False (Test-GpuIsBlackwellRtx50 "NVIDIA RTX 5000 Ada Generation") "RTX 5000 Ada is NOT Blackwell"
Assert-False (Test-GpuIsBlackwellRtx50 "NVIDIA Quadro RTX 5000") "Quadro RTX 5000 is NOT Blackwell"
Assert-False (Test-GpuIsBlackwellRtx50 "NVIDIA GeForce RTX 4090") "RTX 4090 is NOT Blackwell"

# Pinned SHA-256 runtime status cache
$tmp = New-TempDir "shacache"
$f = [IO.Path]::Combine($tmp, "sample.dll")
$cp = [IO.Path]::Combine($tmp, "cache.json")
[IO.File]::WriteAllText($f, "rebar-runtime-bytes")
$h1 = Get-CachedFileSha256 $f $cp
$h2 = Get-CachedFileSha256 $f $cp
Assert-True (Test-Sha256Hex $h1) "cached hash is valid 64-char hex"
Assert-Equal $h1 $h2 "cache returns identical hash on repeat lookup"
Assert-True ([IO.File]::Exists($cp)) "cache file persisted to disk"

# MSVC >= 14.28 check and x86-64-v3 CPU check
Assert-True (Test-MsvcVersionMeetsMinimum "14.42.34433") "MSVC 14.42 meets >= 14.28"
Assert-True (Test-MsvcVersionMeetsMinimum "14.28.29333") "MSVC 14.28 meets >= 14.28"
Assert-False (Test-MsvcVersionMeetsMinimum "14.27.29110") "MSVC 14.27 rejected"
$cpu = Test-CpuX86_64V3
Assert-True ($cpu.Summary -ne "") "CPU x86-64-v3 probe returns readable summary"
