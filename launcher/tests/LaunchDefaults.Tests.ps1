# tests/LaunchDefaults.Tests.ps1: what the launcher starts the game with when nothing was changed
# (the start options the downstream's launcher passes: -skipToIIS after "--", ray tracing on the
# hardware path, 8 subrender workers, lazy pipelines off, ultrawide off, no overlay), the new
# Play-page options (Skip title intro, GPU crash details, Minimise while playing) and that an
# older settings file without them reads as these defaults.

$folders = [ordered]@{ Root = "C:\R"; GameDir = "D:\G"; SourceDir = ""; FidelityFxDir = ""; DataDir = "C:\D"; CacheDir = "C:\C" }

# ---- defaults of a fresh settings object
$s = New-RebarSettings
Assert-True ([bool]$s.SkipToIIS) "Skip title intro is on by default"
Assert-False ([bool]$s.GpuCrashDiagnostics) "GPU crash details are off by default"
Assert-True ([bool]$s.AutoMinimize) "Minimise while playing is on by default"

# ---- the title's own arguments follow "--", last on the line
$argv = @(Get-GameArgumentList $s $folders)
Assert-True ($argv.Count -ge 2 -and $argv[-2] -ceq "--" -and $argv[-1] -ceq "-skipToIIS") "the argument list ends with -- -skipToIIS ($($argv -join ' '))"
Assert-True ((Get-GameArguments $s $folders).EndsWith(" -- -skipToIIS")) "the command line ends with -- -skipToIIS"
$s.SkipToIIS = $false
Assert-False (@(Get-GameArgumentList $s $folders) -contains "--") "with Skip title intro off nothing follows the rebar arguments"
Assert-False ((Get-GameArguments $s $folders).Contains("skipToIIS")) "and -skipToIIS is not on the command line"
Assert-equal 0 @(Get-TitleArguments $s).Count "no title arguments when it is off"
$s.SkipToIIS = $true
Set-SwitchValue $s "--stream-budget" "2500"
$line = Get-GameArguments $s $folders
Assert-True ($line.EndsWith("--stream-budget 2500 -- -skipToIIS")) "a run flag with a value still comes before the title's arguments ($line)"

# ---- the switches sent when the user changed nothing
$env0 = Get-GameEnvironment (New-RebarSettings) $folders
Assert-equal "hardware" ([string]$env0["REBAR_RT"]) "ray tracing: the hardware path by default"
Assert-False ($env0.Contains("REBAR_SUBRENDER_WORKERS")) "subrender workers left unset so vodka auto-picks by CPU threads"
Assert-equal "0" ([string]$env0["REBAR_LAZY_PIPELINES"]) "lazy pipelines off by default"
Assert-equal "0" ([string]$env0["REBAR_ULTRAWIDE"]) "ultrawide off by default"
Assert-equal "1" ([string]$env0["REBAR_BORDERLESS_COMPOSED"]) "borderless keeps compositing by default (recommended)"
Assert-equal "0" ([string]$env0["REBAR_PERF_OVERLAY"]) "no performance overlay by default, said outright"
Assert-False ($env0.Contains("REBAR_SL_BUFFERS")) "Streamline swap-chain buffers left at vodka default"
Assert-False ($env0.Contains("REBAR_D3D12_DRED")) "DRED is not asked for by default"

# ---- every one of them can still be changed
$s2 = New-RebarSettings
Set-SwitchValue $s2 "REBAR_RT" "off"
Set-SwitchValue $s2 "REBAR_SUBRENDER_WORKERS" "5"
Set-SwitchValue $s2 "REBAR_LAZY_PIPELINES" "1"
Set-SwitchValue $s2 "REBAR_ULTRAWIDE" "1"
$env2 = Get-GameEnvironment $s2 $folders
Assert-equal "off" ([string]$env2["REBAR_RT"]) "ray tracing can be turned off"
Assert-equal "5" ([string]$env2["REBAR_SUBRENDER_WORKERS"]) "workers can go back to the title's 5"
Assert-equal "1" ([string]$env2["REBAR_LAZY_PIPELINES"]) "lazy pipelines can be turned on"
Assert-equal "1" ([string]$env2["REBAR_ULTRAWIDE"]) "ultrawide can be turned on"
$nativeUw = [string](Get-PrimaryDisplaySize)
if ($nativeUw -ne "") {
    Assert-equal $nativeUw ([string]$env2["REBAR_RESOLUTION"]) "Auto with Ultrawide keeps the primary display's native size"
}
$sUwExplicit = New-RebarSettings
Set-SwitchValue $sUwExplicit "REBAR_ULTRAWIDE" "1"
Set-SwitchValue $sUwExplicit "REBAR_RESOLUTION" "3440x1440"
Assert-equal "3440x1440" ([string](Get-GameEnvironment $sUwExplicit $folders)["REBAR_RESOLUTION"]) "an explicit ultrawide size is kept"
$sPro = New-RebarSettings
$sPro.Console = "ps5-pro"
Assert-True ((Get-GameArguments $sPro $folders) -match '--console series-x') "PS5 Pro still launches with --console series-x"
$s3 = New-RebarSettings; $s3.FpsOverlay = $true
Assert-equal "mini" ([string](Get-GameEnvironment $s3 $folders)["REBAR_PERF_OVERLAY"]) "the FPS overlay still says mini"
$s3.ShowPanel = $true
Assert-equal "1" ([string](Get-GameEnvironment $s3 $folders)["REBAR_PERF_OVERLAY"]) "the full panel still wins"

# ---- GPU crash details: DRED on its own
$s4 = New-RebarSettings; $s4.GpuCrashDiagnostics = $true
Assert-equal "1" ([string](Get-GameEnvironment $s4 $folders)["REBAR_D3D12_DRED"]) "GPU crash details set REBAR_D3D12_DRED=1 without run logs"
$s5 = New-RebarSettings; $s5.KeepLogs = $true; $s5.AdvancedLogging = $true
Assert-equal "1" ([string](Get-GameEnvironment $s5 $folders)["REBAR_D3D12_DRED"]) "advanced logging still sets DRED"

# ---- the settings file: the new fields round trip, an old file reads as the defaults
$dir = New-TempDir "launch defaults"
$path = [IO.Path]::Combine($dir, "settings.json")
$s6 = New-RebarSettings; $s6.SkipToIIS = $false; $s6.GpuCrashDiagnostics = $true; $s6.AutoMinimize = $false
Save-RebarSettings $s6 $path
$back = (Read-RebarSettings $path).Settings
Assert-True (-not [bool]$back.SkipToIIS -and [bool]$back.GpuCrashDiagnostics -and -not [bool]$back.AutoMinimize) "the three options are saved and read back"
$json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
$old = [ordered]@{}
foreach ($p in $json.PSObject.Properties) { if ($p.Name -notin "SkipToIIS", "GpuCrashDiagnostics", "AutoMinimize") { $old[$p.Name] = $p.Value } }
[IO.File]::WriteAllText($path, ($old | ConvertTo-Json -Depth 6))
$read = Read-RebarSettings $path
Assert-True ([bool]$read.Settings.SkipToIIS -and -not [bool]$read.Settings.GpuCrashDiagnostics -and [bool]$read.Settings.AutoMinimize) "a file from before them reads as the new defaults"
Assert-equal 0 @($read.FellBack).Count "and says nothing is wrong with it"
$bad = [ordered]@{ SkipToIIS = "yes" }
[IO.File]::WriteAllText($path, ($bad | ConvertTo-Json))
$readBad = Read-RebarSettings $path
Assert-True ([bool]$readBad.Settings.SkipToIIS -and @($readBad.FellBack | Where-Object { $_ -like "SkipToIIS*" }).Count -eq 1) "a wrong kind of value falls back to the default and is reported"

