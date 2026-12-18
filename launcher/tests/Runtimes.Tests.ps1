# tests/Runtimes.Tests.ps1: the read-only Runtimes status (Tools page): which vendor runtimes rebar.exe
# can find, what a missing one costs (the document's wording), which switch the launch sets for a folder
# found elsewhere, and the optional get-runtimes.ps1 -Status lines. Temp folders only; no vendor file
# is copied or downloaded.

$rt = New-TempDir "runtimes [r]"
$oldHome = $env:REBAR_LAUNCHER_HOME
$oldScript = $env:REBAR_LAUNCHER_RUNTIMES_SCRIPT
$keep = @{}
foreach ($n in "REBAR_DLSS_PATH", "REBAR_FSR_PATH", "REBAR_SHADER_REPLACE", "REBAR_STREAMLINE_DIR", "REBAR_AGILITY", "REBAR_MFG_UNLOCKER") { $keep[$n] = [Environment]::GetEnvironmentVariable($n); [Environment]::SetEnvironmentVariable($n, $null) }
try {
    function New-Stub([string]$Path) { [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path)); [IO.File]::WriteAllText($Path, "stub") }
    $exeDir = Join-Path $rt "pkg"
    $exe = Join-Path $exeDir "rebar.exe"
    New-Stub $exe
    $homeDir = Join-Path $rt "home"
    [void][IO.Directory]::CreateDirectory($homeDir)
    $env:REBAR_LAUNCHER_HOME = $homeDir
    $env:REBAR_LAUNCHER_RUNTIMES_SCRIPT = Join-Path $rt "none.ps1"
    $ids = @("dlss", "streamline", "fsr", "d3d12", "shader-replace", "mfg")

    # ------------------------------------------------------------ nothing there
    $st = Get-RuntimeSdkStatus -ExePath $exe -Root (Join-Path $rt "root") -RebarHome $homeDir
    Assert-Equal $ids @($st.Items | ForEach-Object { [string]$_.Id }) "the runtimes are DLSS, Streamline, FSR, D3D12, replacement shaders and the MFG unlocker"
    Assert-Equal 6 @($st.Missing).Count "with an empty folder all six are missing"
    Assert-Equal @("shader-replace") @($st.MissingNeeded | ForEach-Object { [string]$_.Id }) "only the replacement shaders are needed (rebar.exe stops without them)"
    foreach ($i in @($st.Items)) {
        Assert-True ([string]$i.Cost -ne "" -or $i.Id -eq "mfg") "a missing $($i.Id) says what it costs ($($i.Cost.Length) characters of the document's wording)"
        Assert-True ($null -eq $i.AutoEnv) "nothing found, so no switch is set for $($i.Id)"
    }
    $sr = @($st.Items | Where-Object { $_.Id -eq "shader-replace" })[0]
    Assert-True ($sr.Cost -match 'REBAR_SHADER_REPLACE|shader') "the shader cost is the catalog row's text"
    Assert-True ((@($st.Items | Where-Object { $_.Id -eq "d3d12" })[0]).Note -match "Windows' own D3D12") "a missing Agility SDK says rebar.exe falls back to Windows' own D3D12"
    Assert-Equal 0 @((Get-RuntimeAutoEnvironment $st).Keys).Count "nothing to set for the launch"

    # ------------------------------------------------------------ beside rebar.exe: found by rebar.exe itself
    New-Stub (Join-Path $exeDir "dlss\nvngx_dlss.dll")
    New-Stub (Join-Path $exeDir "dlss\sl.interposer.dll")
    New-Stub (Join-Path $exeDir "fsr\amd_fidelityfx_dx12.dll")
    New-Stub (Join-Path $exeDir "D3D12\D3D12Core.dll")
    New-Stub (Join-Path $exeDir "shader-replace\a.bin")
    $st = Get-RuntimeSdkStatus -ExePath $exe -Root (Join-Path $rt "root") -RebarHome $homeDir
    foreach ($id in @("dlss", "streamline", "fsr", "d3d12", "shader-replace")) {
        $i = @($st.Items | Where-Object { $_.Id -eq $id })[0]
        Assert-True $i.Present "$id beside rebar.exe is present ($($i.Note))"
        Assert-True ($null -eq $i.AutoEnv) "and needs no switch: rebar.exe finds it itself ($id)"
    }
    Assert-Equal @("mfg") @($st.Missing | ForEach-Object { [string]$_.Id }) "only the MFG unlocker is still missing"
    Assert-Equal 0 @((Get-RuntimeAutoEnvironment $st).Keys).Count "so the launch sets nothing"
    Remove-Item -LiteralPath (Join-Path $exeDir "D3D12") -Recurse -Force
    $env:REBAR_AGILITY = "0"
    $off = @((Get-RuntimeSdkStatus -ExePath $exe -RebarHome $homeDir).Items | Where-Object { $_.Id -eq "d3d12" })[0]
    Assert-True ($off.Note -match "REBAR_AGILITY=0") "REBAR_AGILITY=0 is named as the reason Windows' runtime is used"
    $env:REBAR_AGILITY = $null

    # ------------------------------------------------------------ found elsewhere: the launch sets the switch
    $exe2Dir = Join-Path $rt "bare"
    $exe2 = Join-Path $exe2Dir "rebar.exe"
    New-Stub $exe2
    New-Stub (Join-Path $homeDir "dlss\nvngx_dlss.dll")
    New-Stub (Join-Path $homeDir "dlss\sl.interposer.dll")
    New-Stub (Join-Path $homeDir "fsr\amd_fidelityfx_dx12.dll")
    New-Stub (Join-Path $homeDir "shader-replace\a.bin")
    $st = Get-RuntimeSdkStatus -ExePath $exe2 -Root (Join-Path $rt "root") -RebarHome $homeDir
    $auto = Get-RuntimeAutoEnvironment $st
    Assert-Equal (Join-Path $homeDir "dlss") $auto["REBAR_DLSS_PATH"] "a dlss\ under %LOCALAPPDATA%\rebar sets REBAR_DLSS_PATH"
    Assert-Equal (Join-Path $homeDir "fsr") $auto["REBAR_FSR_PATH"] "an fsr\ there sets REBAR_FSR_PATH"
    Assert-Equal (Join-Path $homeDir "shader-replace") $auto["REBAR_SHADER_REPLACE"] "a shader-replace\ there sets REBAR_SHADER_REPLACE"
    Assert-True (-not $auto.Contains("REBAR_STREAMLINE_DIR")) "Streamline found in the DLSS folder needs no switch of its own (rebar.exe reads REBAR_DLSS_PATH)"
    Assert-True (-not $auto.Contains("REBAR_AGILITY") -and -not $auto.Contains("REBAR_MFG_UNLOCKER")) "no switch exists for the Agility SDK, and none is invented for the MFG unlocker"
    Assert-Equal @("d3d12", "mfg") @($st.Missing | ForEach-Object { [string]$_.Id } | Sort-Object) "the Agility SDK (beside rebar.exe only) and the unlocker stay missing"
    $s = New-RebarSettings
    $s.Exe = $exe2
    $folders = [ordered]@{ Root = (Join-Path $rt "root"); GameDir = (Join-Path $rt "game"); SourceDir = ""; FidelityFxDir = ""; DataDir = (Join-Path $rt "root\data"); CacheDir = (Join-Path $rt "root\cache") }
    $launch = Get-GameEnvironment $s $folders
    Assert-Equal (Join-Path $homeDir "dlss") ([string]$launch["REBAR_DLSS_PATH"]) "the launch environment carries it"
    Assert-Equal (Join-Path $homeDir "shader-replace") ([string]$launch["REBAR_SHADER_REPLACE"]) "and the shaders folder"
    Assert-True (-not (Get-GameEnvironment $s $folders -NoRuntimes).Contains("REBAR_SHADER_REPLACE")) "-NoRuntimes leaves the discovered ones out"
    # a switch the user already set wins
    Set-SwitchValue $s "REBAR_DLSS_PATH" "Q:\mine"
    Assert-Equal "Q:\mine" ([string](Get-GameEnvironment $s $folders)["REBAR_DLSS_PATH"]) "a REBAR_DLSS_PATH set in the settings is not replaced"
    $env:REBAR_FSR_PATH = (Join-Path $rt "elsewhere")
    $st = Get-RuntimeSdkStatus -ExePath $exe2 -RebarHome $homeDir
    Assert-True ($null -eq (@($st.Items | Where-Object { $_.Id -eq "fsr" })[0]).AutoEnv) "one set in the process environment is not replaced either"
    $env:REBAR_FSR_PATH = $null
    $env:REBAR_SHADER_REPLACE = "0"
    $sr0 = @((Get-RuntimeSdkStatus -ExePath $exe -RebarHome $homeDir).Items | Where-Object { $_.Id -eq "shader-replace" })[0]
    Assert-True ($sr0.Present -and $sr0.Note -match "REBAR_SHADER_REPLACE=0") "REBAR_SHADER_REPLACE=0 needs no folder"
    $env:REBAR_SHADER_REPLACE = $null

    # ------------------------------------------------------------ get-runtimes.ps1 -Status lines
    $rows = @(ConvertFrom-RuntimesStatusText ("dlss`tpresent`tC:\x\dlss`t2 files`r`nfsr`tmissing`t-`tnot fetched`r`nnoise without tabs`r`nshaders`tpresent`t`t`r`n"))
    Assert-Equal @("dlss", "fsr", "shaders") @($rows | ForEach-Object { [string]$_.Id }) "id, state, where, detail lines are read, other lines ignored"
    Assert-Equal "2 files" ([string]$rows[0].Detail) "the detail is kept"
    $fx = Join-Path $rt "get-runtimes.ps1"
    [IO.File]::WriteAllText($fx, 'param([switch]$Status, [switch]$Fetch)' + "`r`n" + 'if ($Fetch) { "FETCHED" | Out-File (Join-Path $PSScriptRoot "fetched.txt"); exit 3 }' + "`r`n" + 'if ($Status) { "dlss`tpresent`tC:\fx\dlss`t2 files"; "shaders`tmissing`t-`tnone"; "d3d12`tmissing`t-`tno core dll" }' + "`r`n")
    $env:REBAR_LAUNCHER_RUNTIMES_SCRIPT = $fx
    Assert-Equal $fx (Find-RuntimesScript) "REBAR_LAUNCHER_RUNTIMES_SCRIPT names the script"
    $st = Add-RuntimesScriptInfo (Get-RuntimeSdkStatus -ExePath $exe2 -RebarHome $homeDir)
    Assert-Equal $fx ([string]$st.ScriptPath) "the status says which script answered"
    Assert-True ((@($st.Items | Where-Object { $_.Id -eq "dlss" })[0]).Script -match 'present, C:\\fx\\dlss, 2 files') "a runtime shows the script's state, place and detail"
    Assert-True ((@($st.Items | Where-Object { $_.Id -eq "shader-replace" })[0]).Script -match 'missing, none') "the script's 'shaders' is the item 'shader-replace'"
    Assert-Equal "" ([string](@($st.Items | Where-Object { $_.Id -eq "fsr" })[0]).Script) "an id the script does not print has no script line"
    Assert-True (@($st.Items | Where-Object { $_.Id -eq "dlss" })[0].Present) "the launcher's own check still decides"
    Assert-False ([IO.File]::Exists((Join-Path $rt "fetched.txt"))) "only -Status is ever passed: nothing is fetched"
    $env:REBAR_LAUNCHER_RUNTIMES_SCRIPT = Join-Path $rt "none.ps1"
    $st = Add-RuntimesScriptInfo (Get-RuntimeSdkStatus -ExePath $exe2 -RebarHome $homeDir)
    Assert-Equal "" ([string]$st.ScriptPath) "without the script the panel uses the launcher's own checks"
    $env:REBAR_LAUNCHER_RUNTIMES_SCRIPT = $null
    $root = New-TempDir "runtimes-layout"
    [void][IO.Directory]::CreateDirectory((Join-Path $root "launcher"))
    [void][IO.Directory]::CreateDirectory((Join-Path $root "scripts\get"))
    Assert-Equal "" (Find-RuntimesScript (Join-Path $root "launcher")) "no script in the repository layout: none"
    [IO.File]::WriteAllText((Join-Path $root "scripts\get\get-runtimes.ps1"), "# x")
    Assert-Equal (Join-Path $root "scripts\get\get-runtimes.ps1") (Find-RuntimesScript (Join-Path $root "launcher")) "scripts\get\get-runtimes.ps1 above the launcher is found"
    $oldBuild = $env:REBAR_BUILD_EXE
    try {
        $pkg = New-TempDir "runtimes-package"
        [void][IO.Directory]::CreateDirectory((Join-Path $pkg "scripts\get"))
        [IO.File]::WriteAllText((Join-Path $pkg "scripts\get\get-runtimes.ps1"), "# x")
        $env:REBAR_BUILD_EXE = Join-Path $pkg "rebar.exe"
        Assert-Equal (Join-Path $pkg "scripts\get\get-runtimes.ps1") (Find-RuntimesScript (New-TempDir "runtimes-lonely")) "the package of the rebar.exe that started the launcher is searched (scripts\get beside it)"
    } finally { $env:REBAR_BUILD_EXE = $oldBuild }
    # ------------------------------------------------ before-launch warning: the missing runtimes this launch uses
    $fake = {
        param([string[]]$Missing)
        $items = @(foreach ($id in "dlss", "streamline", "fsr", "d3d12", "shader-replace", "mfg") {
            [pscustomobject]@{ Id = $id; Label = "RT $id"; Needed = "optional"; Present = ($Missing -notcontains $id); Note = "note $id"; Cost = "cost $id" } })
        [pscustomobject]@{ Items = $items }
    }
    $ids = { param($w) (@($w | Where-Object { $null -ne $_ } | ForEach-Object { $_.Item.Id }) -join ",") }
    Assert-Equal "" (& $ids (Get-RuntimeLaunchWarnings (& $fake @()) ([ordered]@{}))) "nothing missing: no warning"
    Assert-Equal "shader-replace,d3d12" (& $ids (Get-RuntimeLaunchWarnings (& $fake @("shader-replace", "d3d12")) ([ordered]@{}))) "the replacement shaders and D3D12 are always used"
    Assert-Equal "" (& $ids (Get-RuntimeLaunchWarnings (& $fake @("shader-replace", "d3d12")) ([ordered]@{ REBAR_SHADER_REPLACE = "0"; REBAR_AGILITY = "0" }))) "unless switched off"
    Assert-Equal "dlss" (& $ids (Get-RuntimeLaunchWarnings (& $fake @("dlss", "streamline", "fsr")) ([ordered]@{ REBAR_UPSCALER = "dlss"; REBAR_FRAME_GENERATOR = "dlss" }))) "DLSS upscaling and frame generation on the layer's own path need DLSS, not Streamline or FSR"
    $slEnv = [ordered]@{ REBAR_UPSCALER = "dlss"; REBAR_FRAME_GENERATOR = "dlss"; REBAR_FRAME_GENERATION = "4x"; REBAR_FG_BACKEND = "streamline" }
    $w = @(Get-RuntimeLaunchWarnings (& $fake @("streamline")) $slEnv)
    Assert-True ($w.Count -eq 1 -and $w[0].Item.Id -eq "streamline" -and $w[0].Why -match '^REBAR_FG_BACKEND=streamline') "the Streamline backend needs Streamline"
    Assert-Equal "" (& $ids (Get-RuntimeLaunchWarnings (& $fake @("streamline")) ([ordered]@{ REBAR_FRAME_GENERATOR = "fsr"; REBAR_FG_BACKEND = "streamline" }))) "but not with FSR frame generation"
    $w = @(Get-RuntimeLaunchWarnings (& $fake @("dlss")) ([ordered]@{ REBAR_UPSCALER = "dlss"; REBAR_FRAME_GENERATOR = "dlss" }))
    Assert-True ($w.Count -eq 1 -and $w[0].Why -match 'REBAR_UPSCALER=dlss' -and $w[0].Why -match 'REBAR_FRAME_GENERATOR=dlss') "one runtime used twice is one entry naming both settings"
    Assert-Equal "fsr" (& $ids (Get-RuntimeLaunchWarnings (& $fake @("fsr", "dlss")) ([ordered]@{ REBAR_UPSCALER = "fsr"; REBAR_FRAME_GENERATOR = "2" }))) "FSR by name or number"
    Assert-Equal "" (& $ids (Get-RuntimeLaunchWarnings (& $fake @("fsr")) ([ordered]@{}))) "unset upscaler and frame generator: a missing FSR is fine while DLSS is there"
    Assert-Equal "dlss,fsr" (& $ids (Get-RuntimeLaunchWarnings (& $fake @("dlss", "fsr", "streamline")) ([ordered]@{}))) "unset, with neither DLSS nor FSR: warned"
    Assert-Equal "mfg" (& $ids (Get-RuntimeLaunchWarnings (& $fake @("mfg")) ([ordered]@{ REBAR_MFG_UNLOCKER = "1" }))) "the MFG unlocker when it is on"
    Assert-Equal "" (& $ids (Get-RuntimeLaunchWarnings (& $fake @("mfg")) ([ordered]@{}))) "and not when it is off"
    Assert-True ($null -eq (Get-RuntimeWarning @())) "no missing runtime: no dialog"
    $one = Get-RuntimeWarning @(Get-RuntimeLaunchWarnings (& $fake @("d3d12")) ([ordered]@{}))
    Assert-True ($one.Title -eq "Missing runtimes" -and $one.Message -match 'A runtime this launch uses is missing' -and $one.Message -match 'RT d3d12: missing' -and $one.Message -match 'crash' -and $one.Message -match 'Fetch missing' -and $one.Details -match 'cost d3d12') "the runtime warning: what is missing, what can happen, the fix, the cost"
    Assert-True ((Get-RuntimeWarning @(Get-RuntimeLaunchWarnings (& $fake @("d3d12", "shader-replace")) ([ordered]@{}))).Message -match '^2 runtimes') "and counts several"
    Assert-True ($one.Message -match 'Agility SDK') "each runtime says what this launch loses without it"
    $rtx = [pscustomobject]@{ Gpu = "NVIDIA GeForce RTX 5080"; VramGb = 15.9; RamGb = 61.7; Cores = 16 }
    $advice = Get-FrameGenerationAdvice $rtx
    Assert-True ($advice -match 'REBAR_FRAME_GENERATION=4x or more' -and $advice -match 'REBAR_FG_BACKEND=streamline' -and $advice -match 'REBAR_UPSCALER=dlss') "the recommended frame generation settings for an RTX 50 card, in one line"
    Assert-Equal "" (Get-FrameGenerationAdvice ([pscustomobject]@{ Gpu = "NVIDIA GeForce GTX 1080"; VramGb = 8; RamGb = 12; Cores = 8 })) "none for a card without DLSS frame generation"
    $sl = Get-RuntimeWarning @(Get-RuntimeLaunchWarnings (& $fake @("streamline")) $slEnv) $slEnv $rtx
    Assert-True ($sl.Title -match 'frame generation will not work' -and $sl.Message -match 'Frame generation will not work until Streamline is downloaded' -and $sl.Message -match 'Use recommended' -and $sl.Message -match 'Fetch missing') "a missing Streamline on its backend: frame generation will not work, a pointer to the recommended settings, the fix"
    Assert-True ((Get-RuntimeImpact "streamline" ([ordered]@{})) -match 'judders') "Streamline off its backend: only that backend needs it"
    # ------------------------------------------------ before-launch warning: settings that stop frame generation
    Assert-True ($null -eq (Get-FrameGenerationSettingsWarning ([ordered]@{ REBAR_FRAME_GENERATION = "off"; REBAR_FG_BACKEND = "streamline" }) $rtx)) "frame generation off: nothing to warn of"
    Assert-True ($null -eq (Get-FrameGenerationSettingsWarning ([ordered]@{ REBAR_FRAME_GENERATION = "6x"; REBAR_FG_BACKEND = "streamline"; REBAR_SL_BUFFERS = "8"; REBAR_UPSCALER = "dlss" }) $rtx)) "the recommended settings: nothing to warn of"
    $fw = Get-FrameGenerationSettingsWarning ([ordered]@{ REBAR_FRAME_GENERATION = "6x"; REBAR_FG_BACKEND = "streamline" }) $rtx
    Assert-True ($fw.Id -eq "frame-generation" -and $fw.Message -match '4 buffers \(REBAR_SL_BUFFERS unset\)' -and $fw.Message -match 'REBAR_SL_BUFFERS=8' -and $fw.Message -match 'Recommended for frame generation on this PC') "Streamline at 6x with 4 buffers: warned, with the fix and the recommended settings"
    Assert-True ($null -eq (Get-FrameGenerationSettingsWarning ([ordered]@{ REBAR_FRAME_GENERATION = "2x"; REBAR_FG_BACKEND = "streamline" }) $rtx)) "2x has room in 4 buffers"
    Assert-True ((Get-FrameGenerationSettingsWarning ([ordered]@{ REBAR_FRAME_GENERATION = "2x"; REBAR_FG_BACKEND = "streamline"; REBAR_REFLEX = "off" }) $rtx).Message -match 'needs Reflex') "Streamline without Reflex"
    Assert-True ((Get-FrameGenerationSettingsWarning ([ordered]@{ REBAR_FRAME_GENERATION = "2x"; REBAR_UPSCALER = "off" }) $rtx).Message -match 'REBAR_UPSCALER=off') "frame generation without the layer's upscaler"
    Assert-True ((Get-FrameGenerationSettingsWarning ([ordered]@{ REBAR_FRAME_GENERATION = "2x"; REBAR_FRAME_GENERATOR = "dlss" }) ([pscustomobject]@{ Gpu = "NVIDIA GeForce RTX 3080"; VramGb = 10; RamGb = 32; Cores = 16 })).Message -match 'mvfg') "DLSS frame generation on an RTX 30 card: use mvfg or fsr"
    Assert-True ((Get-FrameGenerationSettingsWarning ([ordered]@{ REBAR_FRAME_GENERATION = "2x"; REBAR_FRAME_GENERATOR = "dlss" }) ([pscustomobject]@{ Gpu = "AMD Radeon RX 7900 XTX"; VramGb = 24; RamGb = 32; Cores = 16 })).Message -match 'NVIDIA') "and on an AMD card"
} finally {
    $env:REBAR_LAUNCHER_HOME = $oldHome
    $env:REBAR_LAUNCHER_RUNTIMES_SCRIPT = $oldScript
    foreach ($n in @($keep.Keys)) { [Environment]::SetEnvironmentVariable($n, $keep[$n]) }
}
