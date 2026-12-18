# tests/RunEnd.Tests.ps1: how a run is read and ended: the exit code's diagnosis, frame metrics from
# the present-interval report, the MFG Unlocker's first-launch menu, and the PC Setup additions
# (CPU, shader packs, all-or-nothing save import).

# ---- exit code diagnosis
Assert-equal "" (Get-RunExitDiagnosis 0 "anything") "a clean exit has no diagnosis"
Assert-equal "" (Get-RunExitDiagnosis $null "") "no exit code, no diagnosis"
Assert-equal "" (Get-RunExitDiagnosis 3 "") "a code nothing is known about says nothing"
Assert-True ((Get-RunExitDiagnosis ([int]0x887A0006) "") -match 'GPU failure \(0x887A0006\)') "a DXGI device removed code is a GPU failure"
Assert-True ((Get-RunExitDiagnosis ([int]0xC0000005) "") -match 'Access violation \(0xC0000005\).*pagefile') "an access violation names the pagefile and Hash Check"
Assert-True ((Get-RunExitDiagnosis ([int]0xC0000005) "fault in amdxc64.dll+0x12") -match 'AMD shader compiler') "the log tail names the AMD compiler"
Assert-True ((Get-RunExitDiagnosis ([int]0xC0000005) "nvwgf2umx.dll") -match 'NVIDIA') "the log tail names the NVIDIA driver"
Assert-True ((Get-RunExitDiagnosis ([int]0xC000001D) "") -match 'AVX2') "an illegal instruction points at the CPU check"
Assert-True ((Get-RunExitDiagnosis ([int]0xC0000409) "") -match 'does not name a cause') "0xC0000409 alone is not blamed on anything"
Assert-True ((Get-RunExitDiagnosis ([int]0xC0000409) "host GPU failure: device removed") -match 'reported GPU failure') "0xC0000409 after a device removed is a GPU failure"
Assert-True ((Get-RunExitDiagnosis ([int]0x80000003) "") -match 'Hash Check') "a breakpoint points at the game files"
Assert-True ((Get-RunExitDiagnosis ([int]0xE06D7363) "bad_alloc") -match 'ran out of memory') "an unhandled C++ error with bad_alloc is memory"
Assert-True ((Get-RunExitDiagnosis ([int]0xE06D7363) "0x887a0005") -match 'driver reset') "an unhandled C++ error with a device removed code is a driver reset"
Assert-True ((Get-RunExitDiagnosis ([int]0xE06D7363) "") -match 'did not handle') "an unhandled C++ error otherwise gets the general advice"
Assert-True ((Get-RunExitDiagnosis 1 "os error 1455") -match 'virtual memory') "os error 1455 is the commit limit, whatever the code"
Assert-True ((Get-RunExitDiagnosis 1 "LLVM ERROR: out of memory") -match 'ran out of memory') "an LLVM out of memory is said so"
Assert-True ((Get-RunExitDiagnosis 78 "") -match 'ray tracing') "exit 78 is an unsupported GPU"

# ---- the fps from the log
Assert-equal "19.6 fps, 51.0 ms/frame" (Get-FpsFromLogText "x 19.6 fps, 51.0 ms/frame") "the paired fps line still reads"
$window = "times between presents over 120 frames: min 1 max 2, total interval 1000000 us`n3.0 fps, 333.0 ms/frame"
Assert-equal "120.0 fps, 8.3 ms/frame" (Get-FpsFromLogText $window) "the present-interval report wins: it covers the whole window"
Assert-equal "60.0 fps, 16.7 ms/frame" (Get-FpsFromLogText ($window + "`ntimes between presents over 60 frames: x total interval 1000000 us")) "the newest report wins"
Assert-equal "19.6 fps, 51.0 ms/frame" (Get-FpsFromLogText "times between presents over 0 frames: total interval 0 us`n19.6 fps, 51.0 ms/frame") "a report with zeros is ignored"

# ---- the MFG Unlocker's first-launch menu
Assert-equal "[Overlay]`r`nFirstLaunchMenuShown=1`r`n" (Get-MfgMenuSeenText "") "an empty file gets the section"
Assert-equal "[Overlay]`r`nLayoutScale=1.5`r`nFirstLaunchMenuShown=1`r`n[Diagnostics]`r`nLogging=0`r`n" (Get-MfgMenuSeenText "[Overlay]`nLayoutScale=1.5`n[Diagnostics]`nLogging=0`n") "the key goes at the end of an existing [Overlay]"
Assert-equal "[Overlay]`r`nFirstLaunchMenuShown=1`r`n" (Get-MfgMenuSeenText "[Overlay]`r`nFirstLaunchMenuShown=0`r`n") "a 0 is turned into 1"
Assert-True ($null -eq (Get-MfgMenuSeenText "[overlay]`nFirstLaunchMenuShown = 1`n")) "already 1 (any case, spaces): nothing to write"
Assert-equal "[Diagnostics]`r`nLogging=0`r`n`r`n[Overlay]`r`nFirstLaunchMenuShown=1`r`n" (Get-MfgMenuSeenText "[Diagnostics]`nLogging=0") "another section only: [Overlay] is added at the end"

$work = New-TempDir "mfg menu"
$mfgFolders = [ordered]@{ Root = $work; GameDir = ""; DataDir = ""; CacheDir = "" }
$exeDir = [IO.Path]::Combine($work, "bin"); [void][IO.Directory]::CreateDirectory($exeDir)
$mfgExe = [IO.Path]::Combine($exeDir, "rebar.exe")
$ini = [IO.Path]::Combine($work, "RTX40MFG-UI.ini")
Initialize-MfgMenuSeen ([ordered]@{}) $mfgFolders $mfgExe
Assert-False ([IO.File]::Exists($ini)) "unset and no unlocker present: nothing written"
Initialize-MfgMenuSeen ([ordered]@{ REBAR_MFG_UNLOCKER = "off" }) $mfgFolders $mfgExe
Assert-False ([IO.File]::Exists($ini)) "switched off: nothing written"
Initialize-MfgMenuSeen ([ordered]@{ REBAR_MFG_UNLOCKER = "1" }) $mfgFolders $mfgExe
Assert-True ([IO.File]::Exists($ini) -and [IO.File]::ReadAllText($ini) -match 'FirstLaunchMenuShown=1') "switched on: the menu is marked seen"
[IO.File]::WriteAllText($ini, "[Overlay]`r`nLayoutScale=2`r`n")
Initialize-MfgMenuSeen ([ordered]@{ REBAR_MFG_UNLOCKER = "on" }) $mfgFolders $mfgExe
Assert-True ([IO.File]::ReadAllText($ini) -match 'LayoutScale=2' -and [IO.File]::ReadAllText($ini) -match 'FirstLaunchMenuShown=1') "the user's own settings are kept"
Remove-Item -LiteralPath $ini
[IO.File]::WriteAllText([IO.Path]::Combine($exeDir, "winmm.dll"), "x")
Initialize-MfgMenuSeen ([ordered]@{}) $mfgFolders $mfgExe
Assert-True ([IO.File]::Exists($ini)) "unset with an unlocker beside rebar.exe: marked seen too"

# ---- PC Setup: CPU
$cpuOk = Get-PcSetupCpuCheck $true "Test CPU"
Assert-True ($cpuOk.Status -eq "ok" -and $cpuOk.Id -eq "cpu" -and $cpuOk.Detail -match 'Test CPU') "a CPU with AVX2 is ok"
$cpuBad = Get-PcSetupCpuCheck $false
Assert-True ($cpuBad.Status -eq "bad" -and $cpuBad.Detail -match 'x86-64-v3') "a CPU without AVX2 is bad, with the reason"
Assert-True (@(Get-PcSetupChecks $null $null -Facts ([pscustomobject]@{ Gpu = "Test GPU"; VramGb = 8.0; RamGb = 16.0; Cores = 8 }) | Where-Object { $_.Id -eq "cpu" }).Count -eq 1) "the CPU check is in the list"

# ---- PC Setup: shader packs
$shRoot = New-TempDir "shader audit"
$shExeDir = [IO.Path]::Combine($shRoot, "app"); $shDir = [IO.Path]::Combine($shExeDir, "shader-replace")
[void][IO.Directory]::CreateDirectory($shDir)
$shExe = [IO.Path]::Combine($shExeDir, "rebar.exe")
Assert-equal 0 @(Get-ShaderReplaceDirs "" "" "").Count "no exe and no folder: nothing to audit"
Assert-equal 1 @(Get-ShaderReplaceDirs $shExe "" "").Count "the folder beside the exe is found"
Assert-equal 0 @(Get-ShaderReplaceDirs $shExe "" "0").Count "REBAR_SHADER_REPLACE=0 audits nothing"
$clean = Get-PcSetupShadersCheck (Get-ShaderPackAudit (Get-ShaderReplaceDirs $shExe "" ""))
Assert-equal "ok" $clean.Status "a folder without a marker is clean"
Assert-equal "ok" (Get-PcSetupShadersCheck (Get-ShaderPackAudit @())).Status "no folder at all: ok, the built-in shaders are used"
[IO.File]::WriteAllText([IO.Path]::Combine($shDir, ".shader-pack-version"), "2")
[IO.File]::WriteAllText([IO.Path]::Combine($shDir, "0123456789abcdef.pixel.dxil"), "x")
$foreign = Get-PcSetupShadersCheck (Get-ShaderPackAudit (Get-ShaderReplaceDirs $shExe "" ""))
Assert-True ($foreign.Status -eq "bad" -and $foreign.Fix -eq "Move aside" -and $foreign.Detail -match '\.shader-pack-version') "a pack with the marker is bad and offers Move aside"
$msg = Invoke-PcSetupFix -Id "shaders" -Exe $shExe -Root $shRoot
Assert-True ($msg -match 'Moved 1 foreign') "the fix reports what it did"
Assert-False ([IO.Directory]::Exists($shDir)) "the foreign folder is gone from its place"
$parked = @([IO.Directory]::GetDirectories($shExeDir) | Where-Object { [IO.Path]::GetFileName($_) -like "shader-replace.foreign-*" })
Assert-True ($parked.Count -eq 1 -and [IO.File]::Exists([IO.Path]::Combine($parked[0], "0123456789abcdef.pixel.dxil"))) "it was renamed, nothing deleted"
Assert-True ((Invoke-PcSetupFix -Id "shaders" -Exe $shExe -Root $shRoot) -match 'already clean') "a second run finds nothing to do"

# ---- PC Setup: the save import is all or nothing
$title = Get-PcSetupTitleId
$impRoot = New-TempDir "save import"
$srcData = [IO.Path]::Combine($impRoot, "src", "data")
$srcSlot = [IO.Path]::Combine($srcData, $title, "saves", "p1", "SARC0001")
[void][IO.Directory]::CreateDirectory($srcSlot)
[IO.File]::WriteAllText([IO.Path]::Combine($srcSlot, "0"), "new save")
$destData = [IO.Path]::Combine($impRoot, "dest", "data")
$destSlot = [IO.Path]::Combine($destData, $title, "saves", "p9")
[void][IO.Directory]::CreateDirectory($destSlot)
[IO.File]::WriteAllText([IO.Path]::Combine($destSlot, "keep"), "mine")
$ok = Import-PcSetupSaves $srcData $destData
Assert-True ($ok -match 'Imported 1 save files') "a good import reports its count ($ok)"
$titleDir = [IO.Path]::Combine($destData, $title)
Assert-True ([IO.File]::Exists([IO.Path]::Combine($titleDir, "saves", "p1", "SARC0001", "0")) -and -not [IO.Directory]::Exists([IO.Path]::Combine($titleDir, "saves", "p9"))) "the imported saves are in place"
Assert-True (@([IO.Directory]::GetDirectories($titleDir) | Where-Object { $_ -like "*-importing-*" }).Count -eq 0) "no staging folder is left"
Assert-True ([IO.File]::Exists([IO.Path]::Combine(@([IO.Directory]::GetDirectories($titleDir) | Where-Object { $_ -like "*saves-backup-*" })[0], "p9", "keep"))) "the old saves are in a backup"

# A failing copy (a locked file in the source) leaves the destination as it was.
$srcLocked = [IO.Path]::Combine($srcSlot, "locked")
$lock = [IO.File]::Open($srcLocked, [IO.FileMode]::Create, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
try {
    $before = @([IO.Directory]::GetFileSystemEntries($titleDir) | Sort-Object)
    $threw = $false; $why = ""
    try { [void](Import-PcSetupSaves $srcData $destData) } catch { $threw = $true; $why = $_.Exception.Message }
    Assert-True ($threw -and $why -match 'left as they were') "a failed import says the saves were left as they were ($why)"
    $afterEntries = @([IO.Directory]::GetFileSystemEntries($titleDir) | Sort-Object)
    Assert-equal ($before -join "|") ($afterEntries -join "|") "the destination holds exactly what it did before"
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($titleDir, "saves", "p1", "SARC0001", "0"))) "and the saves still there are the earlier import"
} finally { $lock.Dispose() }
