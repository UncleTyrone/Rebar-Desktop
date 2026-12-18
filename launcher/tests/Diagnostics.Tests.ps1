# tests/Diagnostics.Tests.ps1: post-crash diagnosis, PII log sanitization,
# storage breakdown, Cool Start safe reset (preserving saves/mods), and BFS PE64 game finder.

# Post-crash diagnosis patterns
$d1 = @(Get-RunCrashDiagnosis 1 "fatal: DXGI_ERROR_DEVICE_HUNG on swapchain")
Assert-True ($d1.Count -ge 1 -and $d1[0].Title -match 'GPU') "detects DXGI_ERROR_DEVICE_HUNG"
$d2 = @(Get-RunCrashDiagnosis -1073741515 "")
Assert-True ($d2.Count -ge 1 -and $d2[0].Title -match 'Visual C\+\+') "detects STATUS_DLL_NOT_FOUND VC++ exit code"
$d3 = @(Get-RunCrashDiagnosis 1 "Could not load D3D12Core.dll from Agility SDK")
Assert-True ($d3.Count -ge 1 -and $d3[0].Title -match 'Agility') "detects missing D3D12 Agility SDK"

# PII sanitization
$rawLog = "User C:\Users\Jeff\AppData\Local\rebar on DESKTOP-999 at 192.168.1.42 steam 76561198012345678"
$clean = Format-SanitizedLogText $rawLog "Jeff" "DESKTOP-999"
Assert-False ($clean -match 'Jeff') "username stripped from log"
Assert-False ($clean -match 'DESKTOP-999') "machine name stripped from log"
Assert-False ($clean -match '192\.168\.1\.42') "LAN IP stripped from log"
Assert-False ($clean -match '76561198012345678') "Steam ID stripped from log"
Assert-True ($clean -match '<USER>') "placeholder <USER> inserted"

# Storage breakdown + Cool Start preserves saves & mods while clearing cache/logs
$tmp = New-TempDir "diag"
$homeDir = [IO.Path]::Combine($tmp, "home")
$cacheDir = [IO.Path]::Combine($homeDir, "cache")
$logsDir = [IO.Path]::Combine($homeDir, "logs")
$savesBk = [IO.Path]::Combine($homeDir, "save-backups")
$modsDir = [IO.Path]::Combine($homeDir, "mods")
foreach ($d in @($cacheDir, $logsDir, $savesBk, $modsDir)) { [void][IO.Directory]::CreateDirectory($d) }
[IO.File]::WriteAllText([IO.Path]::Combine($cacheDir, "shader.bin"), ("x" * 2048))
[IO.File]::WriteAllText([IO.Path]::Combine($logsDir, "run.log"), "hello")
[IO.File]::WriteAllText([IO.Path]::Combine($savesBk, "keep.zip"), "precious-save")
[IO.File]::WriteAllText([IO.Path]::Combine($modsDir, "keep.dll"), "precious-mod")

$bd = Get-RebarStorageBreakdown $homeDir $cacheDir
Assert-True ($bd.TotalBytes -gt 2000) "storage breakdown sums bucket sizes"
$cool = Invoke-RebarCoolStart $homeDir $cacheDir
Assert-True ($cool.FreedBytes -gt 2000) "Cool Start freed cache + log bytes"
Assert-False ([IO.Directory]::Exists($cacheDir)) "Cool Start removed shader cache"
Assert-True ([IO.File]::Exists([IO.Path]::Combine($savesBk, "keep.zip"))) "Cool Start preserved save-backups"
Assert-True ([IO.File]::Exists([IO.Path]::Combine($modsDir, "keep.dll"))) "Cool Start preserved mods"

# Auto Game Dump Finder (BFS + PE64 header check)
$gameDump = [IO.Path]::Combine($tmp, "Games\GTA6")
[void][IO.Directory]::CreateDirectory($gameDump)
$exe = [IO.Path]::Combine($gameDump, "game_scarlett_master.exe")
$pe = New-Object byte[] 128
$pe[0] = 0x4D; $pe[1] = 0x5A; $pe[60] = 0x40
$pe[64] = 0x50; $pe[65] = 0x45; $pe[68] = 0x64; $pe[69] = 0x86
[IO.File]::WriteAllBytes($exe, $pe)
$found = @(Find-GameDumpFolders @($tmp) 3)
Assert-Equal 1 $found.Count "BFS game finder locates PE64 game_scarlett_master.exe"
Assert-Equal $gameDump $found[0] "exact game folder returned"
