# lib/PcSetup.ps1: PC Setup checks (pagefile, GPU, driver, preset, NVIDIA shader heap,
# GPU preference, HAGS, game files, remappers/overlays, memory/disk), one-click Fix, and
# save import from another install. Mirrors the class of checks a downstream Tauri Setup
# tab ran; Rebar names only. Functions only; ASCII.

function Get-PcSetupTitleId { "7952987A" }

function Get-PcSetupMinNvidiaDriver { [pscustomobject]@{ Major = 572; Minor = 16 } }

function Get-PcSetupGameFileRelPaths {
    @(
        [pscustomobject]@{ Rel = "appdata0.rpf"; Label = "appdata0.rpf next to game_scarlett_master.exe" },
        [pscustomobject]@{ Rel = "data\ttdb\graphics\ttdb_graphics.ttpf"; Label = "data\ttdb\graphics\ttdb_graphics.ttpf" }
    )
}

function Get-PcSetupRemappers {
    @(
        [pscustomobject]@{ Exe = "ds4windows.exe"; Name = "DS4Windows" },
        [pscustomobject]@{ Exe = "dsx.exe"; Name = "DSX" },
        [pscustomobject]@{ Exe = "rewasd.exe"; Name = "reWASD" },
        [pscustomobject]@{ Exe = "rewasdengine.exe"; Name = "reWASD" },
        [pscustomobject]@{ Exe = "x360ce.exe"; Name = "x360ce" },
        [pscustomobject]@{ Exe = "joytokey.exe"; Name = "JoyToKey" },
        [pscustomobject]@{ Exe = "antimicrox.exe"; Name = "AntiMicroX" }
    )
}

function Get-PcSetupOverlays {
    @(
        [pscustomobject]@{ Exe = "rtss.exe"; Name = "RivaTuner Statistics Server" },
        [pscustomobject]@{ Exe = "msiafterburner.exe"; Name = "MSI Afterburner" }
    )
}

function Get-RecommendedPcPreset([double]$VramGb) {
    # Console profile and texture detail for this much VRAM. $null when Series X is fine.
    if ($VramGb -le 0) { return $null }
    if ($VramGb -lt 7.0) { return [pscustomobject]@{ Console = "series-s"; Texture = "2 levels down" } }
    if ($VramGb -lt 11.0) { return [pscustomobject]@{ Console = "series-s"; Texture = "default" } }
    $null
}

function ConvertFrom-RegQueryValue([string]$Text, [string]$Name) {
    foreach ($line in @($Text -split "`r?`n")) {
        $t = $line.Trim()
        if (-not $t.StartsWith($Name)) { continue }
        $rest = $t.Substring($Name.Length).TrimStart()
        $parts = @($rest -split '\s+', 2)
        if ($parts.Count -lt 2) { continue }
        return $parts[1].Trim()
    }
    $null
}

function ConvertFrom-RegDword([string]$Data) {
    $s = ([string]$Data).Trim()
    try {
        if ($s.StartsWith("0x") -or $s.StartsWith("0X")) { return [Convert]::ToUInt32($s.Substring(2), 16) }
        return [Convert]::ToUInt32($s, 10)
    } catch { $null }
}

function Get-RegValueText([string]$Key, [string]$Name) {
    try {
        $out = & reg.exe query $Key /v $Name 2>$null | Out-String
        if ($LASTEXITCODE -ne 0) { return $null }
        ConvertFrom-RegQueryValue $out $Name
    } catch { $null }
}

function Get-HkcuStringValue([string]$SubKey, [string]$Name) {
    # Registry value names that are file paths (spaces) cannot go through Start-Process
    # reg.exe ArgumentList safely; read them through the .NET hive instead.
    try {
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($SubKey)
        if ($null -eq $key) { return $null }
        try {
            $raw = $key.GetValue($Name)
            if ($null -eq $raw) { return $null }
            return [string]$raw
        } finally { $key.Dispose() }
    } catch { $null }
}

function Set-HkcuStringValue([string]$SubKey, [string]$Name, [string]$Data) {
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($SubKey)
    if ($null -eq $key) { throw "Windows refused the registry write." }
    try {
        $key.SetValue($Name, $Data, [Microsoft.Win32.RegistryValueKind]::String)
    } finally { $key.Dispose() }
}

function Get-RunningImageNames {
    $names = New-Object System.Collections.Generic.List[string]
    try {
        $csv = & tasklist.exe /FO CSV /NH 2>$null
        foreach ($line in @($csv)) {
            if ($line -match '^"([^"]+)"') { $names.Add($Matches[1].ToLowerInvariant()) }
        }
    } catch { }
    $names.ToArray()
}

function Invoke-ElevatedPowerShell([string]$Script) {
    # One UAC prompt. Throws when declined or the elevated process fails.
    $inner = $Script.Replace("'", "''")
    $outer = "`$p = Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden -Wait -PassThru -ArgumentList '-NoProfile','-NonInteractive','-Command','$inner'; exit `$p.ExitCode"
    $p = Start-Process -FilePath "powershell.exe" -WindowStyle Hidden -Wait -PassThru -ArgumentList @(
        "-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-Command", $outer)
    if ($null -eq $p -or $p.ExitCode -ne 0) {
        throw "The change was not made (administrator approval canceled or failed)."
    }
}

function New-PcSetupCheck {
    param(
        [string]$Id,
        [string]$Title,
        [ValidateSet("ok", "warn", "bad", "info")][string]$Status,
        [string]$Detail,
        [string]$Fix = $null,
        [bool]$Admin = $false,
        [bool]$Reboot = $false
    )
    [pscustomobject]@{
        Id = $Id; Title = $Title; Status = $Status; Detail = $Detail
        Fix = $Fix; Admin = $Admin; Reboot = $Reboot
    }
}

function Get-PcSetupPagefileState([string[]]$PagingFiles) {
    if ($null -eq $PagingFiles -or @($PagingFiles).Count -eq 0) { return [pscustomobject]@{ Kind = "none"; MaxMb = 0 } }
    $largest = 0L
    foreach ($file in @($PagingFiles)) {
        $entry = ConvertTo-PageFileEntry $file
        if ($null -eq $entry) { continue }
        if ($entry.Managed -or ($entry.PSObject.Properties["Broken"] -and $entry.Broken)) {
            return [pscustomobject]@{ Kind = "managed"; MaxMb = 0 }
        }
        if ([long]$entry.MaxMb -gt $largest) { $largest = [long]$entry.MaxMb }
    }
    if ($largest -le 0 -and @($PagingFiles | Where-Object { $_ -ne "" }).Count -eq 0) {
        return [pscustomobject]@{ Kind = "none"; MaxMb = 0 }
    }
    [pscustomobject]@{ Kind = "custom"; MaxMb = $largest }
}

function Get-PcSetupPagefileCheck([double]$RamGb, [string[]]$PagingFiles) {
    $title = "Windows pagefile"
    $wanted = [Math]::Max([Math]::Ceiling($RamGb * 1024.0), 16384)
    $state = Get-PcSetupPagefileState $PagingFiles
    switch ($state.Kind) {
        "managed" {
            return New-PcSetupCheck -Id "pagefile" -Title $title -Status "ok" `
                -Detail "System managed: Windows grows it when the game needs more memory."
        }
        "custom" {
            if ([long]$state.MaxMb -ge $wanted) {
                return New-PcSetupCheck -Id "pagefile" -Title $title -Status "ok" `
                    -Detail ("Custom, up to {0} GB." -f ([Math]::Floor([long]$state.MaxMb / 1024)))
            }
            return New-PcSetupCheck -Id "pagefile" -Title $title -Status "bad" `
                -Detail ("Custom and small (up to {0} GB). Shader preparation and the game can crash with 0xC0000005 / 0xC0000409 when it runs out." -f ([Math]::Floor([long]$state.MaxMb / 1024))) `
                -Fix "Set to System Managed" -Admin $true -Reboot $true
        }
        default {
            return New-PcSetupCheck -Id "pagefile" -Title $title -Status "bad" `
                -Detail "Turned off. The game needs one: crashes are likely." `
                -Fix "Set to System Managed" -Admin $true -Reboot $true
        }
    }
}

function Get-PcSetupGpuCheck([string]$Gpu, [double]$VramGb, [bool]$IsNvidia, [bool]$IsAmd) {
    $title = "Graphics card"
    if ([string]$Gpu -eq "") {
        return New-PcSetupCheck -Id "gpu" -Title $title -Status "info" -Detail "Could not be read."
    }
    $vram = "{0} - {1:N0} GB VRAM" -f $Gpu, $VramGb
    if ($IsNvidia) {
        return New-PcSetupCheck -Id "gpu" -Title $title -Status "ok" -Detail $vram
    }
    if ($IsAmd) {
        return New-PcSetupCheck -Id "gpu" -Title $title -Status "warn" `
            -Detail ("{0}. Rebar is tuned and tested on NVIDIA; AMD cards often crash in the shader compiler." -f $vram)
    }
    New-PcSetupCheck -Id "gpu" -Title $title -Status "warn" `
        -Detail ("{0}. Rebar is tuned and tested on NVIDIA." -f $vram)
}

function Get-NvidiaDriverVersionFromGpu([string]$Gpu) {
    # Best-effort: DriverVersion from the display adapter that matches $Gpu.
    try {
        $class = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}"
        foreach ($k in @(Get-ChildItem -Path $class -ErrorAction SilentlyContinue)) {
            $p = Get-ItemProperty -Path $k.PSPath -ErrorAction SilentlyContinue
            if ($null -eq $p -or [string]$p.DriverDesc -ne $Gpu) { continue }
            $ver = [string]$p.DriverVersion
            if ($ver -match '^(\d+)\.(\d+)\.(\d+)\.(\d+)$') {
                $c = [int]$Matches[3]; $d = [int]$Matches[4]
                $joined = ($c % 10) * 10000 + $d
                return [pscustomobject]@{ Major = [int][Math]::Floor($joined / 100); Minor = $joined % 100; Raw = $ver }
            }
        }
    } catch { }
    $null
}

function Get-PcSetupDriverCheck($Driver) {
    if ($null -eq $Driver) { return $null }
    $min = Get-PcSetupMinNvidiaDriver
    $title = "NVIDIA driver"
    $detail = "Version {0}.{1:D2}." -f $Driver.Major, $Driver.Minor
    $ok = ($Driver.Major -gt $min.Major) -or ($Driver.Major -eq $min.Major -and $Driver.Minor -ge $min.Minor)
    if ($ok) {
        return New-PcSetupCheck -Id "driver" -Title $title -Status "ok" -Detail $detail
    }
    New-PcSetupCheck -Id "driver" -Title $title -Status "warn" `
        -Detail ("{0} Older than {1}.{2:D2}: update for DLSS 4 / Frame Generation and fewer driver resets." -f $detail, $min.Major, $min.Minor) `
        -Fix "Get the latest driver"
}

function Get-PcSetupPresetCheck([double]$VramGb, [string]$Console, [string]$Texture) {
    $rec = Get-RecommendedPcPreset $VramGb
    if ($null -eq $rec) { return $null }
    $title = "Settings for your VRAM"
    $wanted = if ($rec.Texture -eq "default") {
        "Series S"
    } else {
        "Series S and Texture Detail -2 levels (fixes textures staying black or blurry on 6 GB cards)"
    }
    $ok = ([string]$Console -ceq [string]$rec.Console) -and (
        [string]$rec.Texture -eq "default" -or [string]$Texture -ceq [string]$rec.Texture -or [string]$Texture -ceq "2"
    )
    if ($ok) {
        return New-PcSetupCheck -Id "preset" -Title $title -Status "ok" `
            -Detail ("Matches the recommendation for {0:N0} GB: {1}." -f $VramGb, $wanted)
    }
    New-PcSetupCheck -Id "preset" -Title $title -Status "warn" `
        -Detail ("Recommended for {0:N0} GB: {1}." -f $VramGb, $wanted) `
        -Fix "Apply recommended"
}

function Get-PcSetupNvProfileCheck([bool]$IsNvidia, [string]$Exe, [int]$HeapMb) {
    if (-not $IsNvidia) { return $null }
    $title = "NVIDIA shader cache profile"
    if ([string]$Exe -eq "" -or -not [IO.File]::Exists($Exe)) {
        return New-PcSetupCheck -Id "nvprofile" -Title $title -Status "info" `
            -Detail "Choose a rebar.exe build on Play first."
    }
    if ($HeapMb -lt 0) {
        return New-PcSetupCheck -Id "nvprofile" -Title $title -Status "info" -Detail "Could not be checked."
    }
    if ($HeapMb -ge 1024) {
        return New-PcSetupCheck -Id "nvprofile" -Title $title -Status "ok" `
            -Detail ("The driver's shader heap is raised for rebar.exe ({0} MiB)." -f $HeapMb)
    }
    New-PcSetupCheck -Id "nvprofile" -Title $title -Status "warn" `
        -Detail "The driver's shader heap is at its default (about 512 MB): 8 GB cards can hit 0x887A0005 device resets." `
        -Fix "Apply NVIDIA profile" -Admin $true
}

function Get-PcSetupAdaptersCheck($Adapters) {
    $all = @($Adapters)
    if ($all.Count -le 1) { return $null }
    $missing = $false
    $parts = @($all | ForEach-Object {
        $driver = [string]$_.Driver
        if ([string]::IsNullOrWhiteSpace($driver)) { $missing = $true; $driver = "unknown" }
        "{0} (driver {1})" -f $_.Name, $driver
    })
    $detail = $parts -join "; "
    if ($missing) {
        return New-PcSetupCheck -Id "adapters" -Title "Detected display adapters" -Status "warn" `
            -Detail ("A display adapter has no driver version. {0}" -f $detail)
    }
    New-PcSetupCheck -Id "adapters" -Title "Detected display adapters" -Status "ok" -Detail $detail
}
function Get-PcSetupGpuPrefCheck([int]$AdapterCount, [string]$Exe) {
    if ($AdapterCount -lt 2) { return $null }
    $title = "GPU used by rebar.exe"
    if ([string]$Exe -eq "" -or -not [IO.File]::Exists($Exe)) {
        return New-PcSetupCheck -Id "gpupref" -Title $title -Status "info" `
            -Detail "Choose a rebar.exe build on Play first."
    }
    $val = Get-HkcuStringValue "Software\Microsoft\DirectX\UserGpuPreferences" $Exe
    if ($null -ne $val -and $val -match 'GpuPreference=2') {
        return New-PcSetupCheck -Id "gpupref" -Title $title -Status "ok" -Detail "Set to High performance."
    }
    New-PcSetupCheck -Id "gpupref" -Title $title -Status "warn" `
        -Detail "This PC has more than one GPU. Windows may run the game on the integrated one (very slow, or 0xC0000409 crashes)." `
        -Fix "Use High performance GPU"
}

function Get-AllGpuAdapters {
    # Per-adapter GPU name + VRAM + driver version across all real display adapters (vodka c00f5ed).
    $list = New-Object System.Collections.Generic.List[object]
    try {
        $class = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}"
        foreach ($k in @(Get-ChildItem -Path $class -ErrorAction SilentlyContinue)) {
            $p = Get-ItemProperty -Path $k.PSPath -ErrorAction SilentlyContinue
            if ($null -eq $p -or $null -eq $p.PSObject.Properties["DriverDesc"]) { continue }
            $desc = ([string]$p.DriverDesc).Trim()
            if ($desc -eq "" -or $desc -match 'Basic|Remote|Virtual') { continue }
            $ver = if ($null -ne $p.PSObject.Properties["DriverVersion"]) { ([string]$p.DriverVersion).Trim() } else { "" }
            $vramGb = 0.0
            if ($null -ne $p.PSObject.Properties["HardwareInformation.qwMemorySize"]) {
                $vramGb = [Math]::Round(([double]$p."HardwareInformation.qwMemorySize") / 1GB, 1)
            }
            $pretty = $ver
            if ($desc -match 'NVIDIA|GeForce|RTX|GTX' -and $ver -match '^(\d+)\.(\d+)\.(\d+)\.(\d+)$') {
                $joined = (([int]$Matches[3]) % 10) * 10000 + ([int]$Matches[4])
                $pretty = "{0}.{1:D2}" -f [int][Math]::Floor($joined / 100), ($joined % 100)
            }
            $list.Add([pscustomobject]@{ Name = $desc; VramGb = $vramGb; Driver = $pretty; RawDriver = $ver })
        }
    } catch { }
    $list.ToArray()
}

function Get-PcSetupHagsCheck([bool]$IsNvidia) {
    if (-not $IsNvidia) { return $null }
    $title = "Hardware-accelerated GPU scheduling"
    $raw = Get-RegValueText "HKLM\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" "HwSchMode"
    $mode = if ($null -ne $raw) { ConvertFrom-RegDword $raw } else { $null }
    $rawCap = Get-RegValueText "HKLM\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" "HwSchTreatExperimentalAsSupported"
    $liveState = ""
    try {
        # Check whether the graphics kernel reports active scheduling (vodka a635166).
        $k = Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" -ErrorAction SilentlyContinue
        if ($null -ne $k -and $null -ne $k.PSObject.Properties["HwSchMode"]) {
            if ([int]$k.HwSchMode -eq 2) { $liveState = "configured on" }
        }
    } catch { }
    if ($mode -eq 2) {
        $note = if ($liveState -ne "") { "Enabled (required for DLSS Frame Generation)." } else { "Enabled (needed for DLSS Frame Generation)." }
        return New-PcSetupCheck -Id "hags" -Title $title -Status "ok" -Detail $note
    }
    New-PcSetupCheck -Id "hags" -Title $title -Status "warn" `
        -Detail "Off: DLSS Frame Generation cannot run without it." `
        -Fix "Turn on" -Admin $true -Reboot $true
}

function Get-PcSetupGameFilesCheck([string]$GameDir) {
    $title = "Game files"
    if ([string]$GameDir -eq "") {
        return New-PcSetupCheck -Id "gamefiles" -Title $title -Status "info" `
            -Detail "Choose the game folder in Settings first."
    }
    $missing = New-Object System.Collections.Generic.List[string]
    foreach ($f in @(Get-PcSetupGameFileRelPaths)) {
        if (-not [IO.File]::Exists([IO.Path]::Combine($GameDir, $f.Rel))) { $missing.Add([string]$f.Label) }
    }
    if ($missing.Count -eq 0) {
        return New-PcSetupCheck -Id "gamefiles" -Title $title -Status "ok" `
            -Detail "The files the game checks at start are there."
    }
    New-PcSetupCheck -Id "gamefiles" -Title $title -Status "bad" `
        -Detail ("Missing: {0}. Re-copy your game dump." -f ($missing -join ", "))
}

function Get-RunningNamedPrograms($Catalog, [string[]]$Procs) {
    $found = New-Object System.Collections.Generic.List[string]
    $seen = @{}
    foreach ($row in @($Catalog)) {
        if ($Procs -contains [string]$row.Exe) {
            $n = [string]$row.Name
            if (-not $seen.ContainsKey($n)) { $seen[$n] = $true; $found.Add($n) }
        }
    }
    $found.ToArray()
}

function Get-PcSetupRemappersCheck([string[]]$Procs) {
    $title = "Controller remappers"
    $found = @(Get-RunningNamedPrograms (Get-PcSetupRemappers) $Procs)
    if ($found.Count -eq 0) {
        return New-PcSetupCheck -Id "remappers" -Title $title -Status "ok" `
            -Detail "None running. If buttons still feel swapped, turn off Steam Input for rebar.exe (when added to Steam) and the controller's own remap app."
    }
    New-PcSetupCheck -Id "remappers" -Title $title -Status "warn" `
        -Detail ("{0} running: it can swap triggers and bumpers or send each button twice. Close it while playing (Rebar reads Xbox, PlayStation and most pads directly)." -f ($found -join ", "))
}

function Get-PcSetupOverlaysCheck([string[]]$Procs) {
    $found = @(Get-RunningNamedPrograms (Get-PcSetupOverlays) $Procs)
    if ($found.Count -eq 0) { return $null }
    New-PcSetupCheck -Id "overlays" -Title "Overlays" -Status "warn" `
        -Detail ("{0} running: its overlay can crash Frame Generation or cost frames. Close it if you have problems." -f ($found -join ", "))
}

function Get-FreeGbOnPath([string]$Path) {
    if ([string]$Path -eq "") { return $null }
    try {
        $root = [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($Path))
        if ([string]$root -eq "") { return $null }
        $info = New-Object System.IO.DriveInfo $root
        return $info.AvailableFreeSpace / 1GB
    } catch { $null }
}

function Get-PcSetupMemoryCheck([double]$RamGb, [string]$CacheDir) {
    $title = "Memory and disk"
    $notes = New-Object System.Collections.Generic.List[string]
    $status = "ok"
    if ($RamGb -gt 0) {
        if ($RamGb -lt 15.0) {
            $status = "warn"
            $notes.Add(("{0:N0} GB RAM: 16 GB or more is needed; keep the pagefile System Managed and close other apps." -f $RamGb))
        } else {
            $notes.Add(("{0:N0} GB RAM." -f $RamGb))
        }
    }
    $free = Get-FreeGbOnPath $CacheDir
    if ($null -ne $free) {
        if ($free -lt 20.0) {
            $status = "warn"
            $notes.Add(("Only {0:N0} GB free on the shader cache drive: keep at least 20 GB free." -f $free))
        } else {
            $notes.Add(("{0:N0} GB free on the shader cache drive." -f $free))
        }
    }
    New-PcSetupCheck -Id "memory" -Title $title -Status $status -Detail ($notes -join " ")
}

function Get-DisplayAdapterCount {
    $n = 0
    try {
        $class = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}"
        foreach ($k in @(Get-ChildItem -Path $class -ErrorAction SilentlyContinue)) {
            $p = Get-ItemProperty -Path $k.PSPath -ErrorAction SilentlyContinue
            if ($null -eq $p -or $null -eq $p.PSObject.Properties["DriverDesc"]) { continue }
            $desc = [string]$p.DriverDesc
            if ($desc -match 'Basic|Remote|Virtual|Microsoft Basic') { continue }
            $n++
        }
    } catch { }
    $n
}

function Test-CpuHasAvx2 {
    # AVX2 (Haswell and later) through Windows' own feature query; true when the query is not there.
    try {
        if ($null -eq ([System.Management.Automation.PSTypeName]"Rebar.CpuFeature").Type) {
            Add-Type -Namespace "Rebar" -Name "CpuFeature" -MemberDefinition '[System.Runtime.InteropServices.DllImport("kernel32.dll")] public static extern bool IsProcessorFeaturePresent(uint feature);' -ErrorAction Stop
        }
        return [bool][Rebar.CpuFeature]::IsProcessorFeaturePresent(40)   # PF_AVX2_INSTRUCTIONS_AVAILABLE
    } catch { return $true }
}

function Get-PcSetupCpuCheck([bool]$Avx2, [string]$CpuName = "") {
    # rebar.exe's release builds target the x86-64-v3 level (AVX2, BMI1/2, FMA, MOVBE, LZCNT: Intel
    # Haswell / AMD Excavator and later). AVX2 is the one Windows reports, and every such CPU has the rest.
    $title = "CPU"
    $name = if ($CpuName -ne "") { " ($CpuName)" } else { "" }
    if ($Avx2) {
        return New-PcSetupCheck -Id "cpu" -Title $title -Status "ok" `
            -Detail "Supports AVX2$name (compatible)."
    }
    New-PcSetupCheck -Id "cpu" -Title $title -Status "bad" `
        -Detail "No AVX2${name}: rebar.exe is built for the x86-64-v3 level (Intel Haswell / AMD Excavator or newer) and will stop with an illegal instruction on this CPU."
}

function Get-ShaderReplaceDirs([string]$Exe, [string]$Root = "", [string]$Override = "") {
    # The shader-replace folders rebar.exe may read from disk, where they exist: the REBAR_SHADER_REPLACE
    # folder when one is set, else beside the exe, in its bin\ and in the Rebar folder.
    $found = New-Object System.Collections.Generic.List[string]
    $cands = New-Object System.Collections.Generic.List[string]
    if ($Override -ne "" -and $Override -ne "0" -and (Test-FullFolderPath $Override)) { $cands.Add($Override) }
    elseif ($Override -eq "") {
        if ($Exe -ne "") {
            $exeDir = [IO.Path]::GetDirectoryName($Exe)
            if ($exeDir) { $cands.Add([IO.Path]::Combine($exeDir, "shader-replace")); $cands.Add([IO.Path]::Combine($exeDir, "bin\shader-replace")) }
        }
        if ($Root -ne "") { $cands.Add([IO.Path]::Combine($Root, "shader-replace")); $cands.Add([IO.Path]::Combine($Root, "bin\shader-replace")) }
    }
    foreach ($c in $cands) { if ([IO.Directory]::Exists($c) -and -not $found.Contains($c)) { $found.Add($c) } }
    $found.ToArray()
}

function Get-ShaderPackAudit([string[]]$Dirs) {
    # A foreign shader pack (one made for another build of the layer) carries a .shader-pack-version
    # marker and uses another layout: pipelines go missing and the 3D world draws black. Rebar's own
    # replacement shaders are compiled into rebar.exe (or its own folder) and carry no such marker.
    $all = @($Dirs | Where-Object { "$_" -ne "" })
    $foreign = New-Object System.Collections.Generic.List[string]
    foreach ($d in $all) {
        try {
            if ([IO.File]::Exists([IO.Path]::Combine($d, ".shader-pack-version"))) { $foreign.Add($d) }
        } catch { }
    }
    [pscustomobject]@{ Checked = $all.Count; Foreign = $foreign.ToArray() }
}

function Get-PcSetupShadersCheck($Audit) {
    $title = "Shader replacements"
    if ($null -eq $Audit -or [int]$Audit.Checked -eq 0) {
        return New-PcSetupCheck -Id "shaders" -Title $title -Status "ok" `
            -Detail "No shader-replace folder next to rebar.exe: the built-in replacement shaders are used."
    }
    $foreign = @($Audit.Foreign)
    if ($foreign.Count -eq 0) {
        return New-PcSetupCheck -Id "shaders" -Title $title -Status "ok" `
            -Detail "Clean: no shader pack from another build in the shader-replace folder."
    }
    New-PcSetupCheck -Id "shaders" -Title $title -Status "bad" `
        -Detail ("A shader pack made for another build is in {0} (it has a .shader-pack-version marker). Its different layout causes missing pipelines and a black 3D world. The folder is renamed (not deleted) so rebar.exe uses its own shaders." -f ($foreign -join ", ")) `
        -Fix "Move aside"
}

function Get-PcSetupChecks {
    # Every check for the current folders/settings. Never throws.
    param(
        $Folders,
        $Settings,
        [int]$HeapMb = -1,
        $Facts = $null
    )
    if ($null -eq $Facts) { $Facts = Get-HardwareFacts }
    $gpu = [string]$Facts.Gpu
    $vram = [double]$Facts.VramGb
    $ram = [double]$Facts.RamGb
    $isNvidia = $gpu -match '(?i)NVIDIA|GeForce'
    $isAmd = $gpu -match '(?i)AMD|Radeon'
    $exe = if ($null -ne $Settings -and $Settings.Contains("Exe")) { [string]$Settings.Exe } else { "" }
    $gameDir = if ($null -ne $Folders) { [string]$Folders.GameDir } else { "" }
    $cacheDir = if ($null -ne $Folders) { [string]$Folders.CacheDir } else { "" }
    $console = if ($null -ne $Settings -and $Settings.Contains("Console")) { [string]$Settings.Console } else { "" }
    $texture = ""
    if ($null -ne $Settings -and $Settings.Contains("Switches")) {
        foreach ($sw in @($Settings.Switches)) {
            if ([string]$sw.Name -ceq "REBAR_TEXTURE_DETAIL") { $texture = [string]$sw.Value; break }
        }
    }
    $paging = $null
    try {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey("SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management")
        if ($null -ne $key) { $paging = @($key.GetValue("PagingFiles")); $key.Close() }
    } catch { $paging = @() }

    $checks = New-Object System.Collections.Generic.List[object]
    $checks.Add((Get-PcSetupGpuCheck $gpu $vram $isNvidia $isAmd))
    $driver = if ($isNvidia) { Get-NvidiaDriverVersionFromGpu $gpu } else { $null }
    $d = Get-PcSetupDriverCheck $driver
    if ($null -ne $d) { $checks.Add($d) }
    $adaptersCheck = Get-PcSetupAdaptersCheck @(Get-AllGpuAdapters)
    if ($null -ne $adaptersCheck) { $checks.Add($adaptersCheck) }
    $p = Get-PcSetupPresetCheck $vram $console $texture
    if ($null -ne $p) { $checks.Add($p) }
    $checks.Add((Get-PcSetupPagefileCheck $ram $paging))
    $nv = Get-PcSetupNvProfileCheck $isNvidia $exe $HeapMb
    if ($null -ne $nv) { $checks.Add($nv) }
    $gp = Get-PcSetupGpuPrefCheck (Get-DisplayAdapterCount) $exe
    if ($null -ne $gp) { $checks.Add($gp) }
    $h = Get-PcSetupHagsCheck $isNvidia
    if ($null -ne $h) { $checks.Add($h) }
    $checks.Add((Get-PcSetupGameFilesCheck $gameDir))
    $procs = @(Get-RunningImageNames)
    $checks.Add((Get-PcSetupRemappersCheck $procs))
    $ov = Get-PcSetupOverlaysCheck $procs
    if ($null -ne $ov) { $checks.Add($ov) }
    $checks.Add((Get-PcSetupMemoryCheck $ram $cacheDir))
    $cpuName = if ($Facts.PSObject.Properties["Cpu"]) { [string]$Facts.Cpu } else { "" }
    $checks.Add((Get-PcSetupCpuCheck (Test-CpuHasAvx2) $cpuName))
    $root = if ($null -ne $Folders) { [string]$Folders.Root } else { "" }
    $override = ""
    if ($null -ne $Settings -and $Settings.Contains("Switches")) {
        foreach ($sw in @($Settings.Switches)) { if ([string]$sw.Name -ceq "REBAR_SHADER_REPLACE") { $override = [string]$sw.Value; break } }
    }
    $checks.Add((Get-PcSetupShadersCheck (Get-ShaderPackAudit (Get-ShaderReplaceDirs $exe $root $override))))
    $checks.ToArray()
}

function Invoke-PcSetupFix {
    # Applies the system fix for check $Id. Returns a one-line message. Throws on failure.
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [string]$Exe = "",
        [int]$HeapMb = 2048,
        [scriptblock]$ApplyNvHeap = $null,
        [string]$Root = ""
    )
    switch ($Id) {
        "pagefile" {
            $drive = [Environment]::GetEnvironmentVariable("SystemDrive")
            if ([string]$drive -eq "") { $drive = "C:" }
            $value = "{0}\pagefile.sys 0 0" -f $drive.TrimEnd('\')
            Invoke-ElevatedPowerShell "Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management' -Name PagingFiles -Type MultiString -Value '$value'"
            return "Pagefile set to System Managed. Restart Windows to apply it."
        }
        "hags" {
            Invoke-ElevatedPowerShell "Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' -Name HwSchMode -Type DWord -Value 2"
            return "Hardware-accelerated GPU scheduling turned on. Restart Windows to apply it."
        }
        "nvprofile" {
            if ($null -ne $ApplyNvHeap) {
                if (-not (& $ApplyNvHeap $HeapMb)) { throw "The NVIDIA profile was not applied." }
            } else {
                if ([string]$Exe -eq "" -or -not [IO.File]::Exists($Exe)) { throw "No rebar.exe to apply the NVIDIA profile to." }
                $p = Start-Process -FilePath $Exe -ArgumentList @("nv-profile") -Verb RunAs -WindowStyle Hidden -Wait -PassThru
                if ($null -eq $p -or $p.ExitCode -ne 0) { throw "The NVIDIA profile was not applied (administrator approval canceled or failed)." }
            }
            return "NVIDIA shader cache profile applied."
        }
        "gpupref" {
            if ([string]$Exe -eq "" -or -not [IO.File]::Exists($Exe)) { throw "No rebar.exe to set the GPU preference for." }
            # Value name is the full exe path; Start-Process reg.exe ArgumentList drops
            # quoting on spaces (e.g. D:\GTA 6\...), so the write never matches the check.
            try {
                Set-HkcuStringValue "Software\Microsoft\DirectX\UserGpuPreferences" $Exe "GpuPreference=2;"
            } catch {
                throw "Windows refused the GPU preference."
            }
            return "rebar.exe now runs on the High performance GPU."
        }
        "shaders" {
            # Move the foreign folders aside (never deleted): rebar.exe then uses its own shaders.
            $moved = 0
            $stamp = [datetime]::UtcNow.ToString("yyyyMMdd-HHmmss")
            $override = ""
            foreach ($dir in @(Get-ShaderReplaceDirs $Exe $Root $override)) {
                if (@((Get-ShaderPackAudit @($dir)).Foreign).Count -eq 0) { continue }
                $to = "$dir.foreign-$stamp"
                [IO.Directory]::Move($dir, $to)
                $moved++
            }
            if ($moved -eq 0) { return "shader-replace is already clean." }
            return "Moved $moved foreign shader folder(s) aside (renamed *.foreign-$stamp). rebar.exe uses its own shaders now."
        }
        "driver" {
            Start-Process "https://www.nvidia.com/Download/index.aspx"
            return "Opened the NVIDIA driver download page."
        }
        default { throw "Nothing to apply for $Id" }
    }
}

function Get-StorySaveSlots([string]$SavesDir) {
    $slots = 0; $newest = [datetime]::MinValue
    if (-not [IO.Directory]::Exists($SavesDir)) { return [pscustomobject]@{ Slots = 0; Newest = $null } }
    try {
        foreach ($f in [IO.Directory]::GetDirectories($SavesDir, "*", [IO.SearchOption]::AllDirectories)) {
            $name = [IO.Path]::GetFileName($f)
            if (-not $name.StartsWith("SARC", [StringComparison]::OrdinalIgnoreCase)) { continue }
            $slots++
            try {
                $t = [IO.Directory]::GetLastWriteTimeUtc($f)
                if ($t -gt $newest) { $newest = $t }
            } catch { }
        }
    } catch { }
    [pscustomobject]@{ Slots = $slots; Newest = $(if ($slots -gt 0) { $newest } else { $null }) }
}

function Resolve-SaveDataDir([string]$Path) {
    # Normalizes a browsed path to the data folder that holds <titleId>\saves.
    # Accepts the data folder, the title folder, the saves folder, or a parent that contains data\.
    if ([string]$Path -eq "" -or -not [IO.Directory]::Exists($Path)) { return $null }
    $title = Get-PcSetupTitleId
    $full = $Path
    try { $full = [IO.Path]::GetFullPath($Path).TrimEnd('\') } catch { return $null }
    $name = [IO.Path]::GetFileName($full)
    if ([IO.Directory]::Exists([IO.Path]::Combine($full, $title, "saves"))) { return $full }
    if ([string]::Equals($name, $title, [StringComparison]::OrdinalIgnoreCase) -and
        [IO.Directory]::Exists([IO.Path]::Combine($full, "saves"))) {
        return [IO.Path]::GetDirectoryName($full)
    }
    if ([string]::Equals($name, "saves", [StringComparison]::OrdinalIgnoreCase)) {
        $titleDir = [IO.Path]::GetDirectoryName($full)
        if ([string]::Equals([IO.Path]::GetFileName($titleDir), $title, [StringComparison]::OrdinalIgnoreCase) -and
            [int](Get-StorySaveSlots $full).Slots -gt 0) {
            return [IO.Path]::GetDirectoryName($titleDir)
        }
    }
    $nested = [IO.Path]::Combine($full, "data")
    if ([IO.Directory]::Exists([IO.Path]::Combine($nested, $title, "saves"))) { return $nested }
    $null
}

function Find-PcSetupSaveSources([string]$CurrentDataDir, [string]$Extra = "") {
    # Other installs' data folders that hold story saves. CurrentDataDir is left out.
    # Scans every %LOCALAPPDATA%\<app>\data (and one level deeper) so larp and any other
    # layer's AppData tree are found without naming them in source.
    $title = Get-PcSetupTitleId
    $candidates = New-Object System.Collections.Generic.List[object]
    $add = {
        param($dir, $label)
        if ([string]$dir -eq "") { return }
        $candidates.Add([pscustomobject]@{ Dir = $dir; Label = $label })
    }
    $local = [Environment]::GetFolderPath("LocalApplicationData")
    if ($local -ne "") {
        & $add ([IO.Path]::Combine($local, "larp", "data")) "AppData larp"
        & $add ([IO.Path]::Combine($local, "rebar", "data")) "AppData rebar"
        try {
            foreach ($entry in [IO.Directory]::GetDirectories($local)) {
                $appName = [IO.Path]::GetFileName($entry)
                & $add ([IO.Path]::Combine($entry, "data")) ("AppData " + $appName)
                try {
                    foreach ($sub in [IO.Directory]::GetDirectories($entry)) {
                        & $add ([IO.Path]::Combine($sub, "data")) ("AppData " + $appName)
                    }
                } catch { }
            }
        } catch { }
    }
    foreach ($root in @("C:\Rebar", "D:\Rebar", "C:\Larp", "D:\Larp")) {
        & $add ([IO.Path]::Combine($root, "data")) $root
    }
    if ([string]$Extra -ne "") {
        $resolved = Resolve-SaveDataDir $Extra
        if ($null -ne $resolved) {
            & $add $resolved "Chosen folder"
        } else {
            & $add $Extra "Chosen folder"
            & $add ([IO.Path]::Combine($Extra, "data")) "Chosen folder"
            # Walk a few levels under the browse root for <title>\saves.
            try {
                $stack = New-Object System.Collections.Generic.Queue[object]
                $stack.Enqueue([pscustomobject]@{ Path = $Extra; Depth = 0 })
                $seenWalk = @{}
                while ($stack.Count -gt 0) {
                    $node = $stack.Dequeue()
                    $p = [string]$node.Path
                    if ($p -eq "" -or -not [IO.Directory]::Exists($p)) { continue }
                    $key = $p.ToLowerInvariant()
                    if ($seenWalk.ContainsKey($key)) { continue }
                    $seenWalk[$key] = $true
                    $hit = Resolve-SaveDataDir $p
                    if ($null -ne $hit) { & $add $hit "Chosen folder"; continue }
                    if ([int]$node.Depth -ge 3) { continue }
                    foreach ($child in [IO.Directory]::GetDirectories($p)) {
                        $stack.Enqueue([pscustomobject]@{ Path = $child; Depth = ([int]$node.Depth + 1) })
                    }
                }
            } catch { }
        }
    }
    $current = ""
    try { if ([string]$CurrentDataDir -ne "") { $current = [IO.Path]::GetFullPath($CurrentDataDir).TrimEnd('\') } } catch { }
    $found = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    foreach ($c in $candidates) {
        $dir = [string]$c.Dir
        if ($dir -eq "" -or -not [IO.Directory]::Exists($dir)) { continue }
        $saves = [IO.Path]::Combine($dir, $title, "saves")
        if (-not [IO.Directory]::Exists($saves)) { continue }
        $canon = $dir
        try { $canon = [IO.Path]::GetFullPath($dir).TrimEnd('\') } catch { }
        if ($current -ne "" -and [string]::Equals($canon, $current, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $key = $canon.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { continue }
        $story = Get-StorySaveSlots $saves
        if ([int]$story.Slots -le 0) { continue }
        $seen[$key] = $true
        $found.Add([pscustomobject]@{
                DataDir = $canon
                Label = [string]$c.Label
                Slots = [int]$story.Slots
                Newest = $story.Newest
            })
    }
    @($found | Sort-Object { if ($null -eq $_.Newest) { [datetime]::MinValue } else { $_.Newest } } -Descending)
}

function Copy-PcSetupTree([string]$From, [string]$To) {
    [void](New-Item -ItemType Directory -Force -Path $To)
    $n = 0
    foreach ($entry in [IO.Directory]::GetFileSystemEntries($From)) {
        $name = [IO.Path]::GetFileName($entry)
        $target = [IO.Path]::Combine($To, $name)
        if ([IO.Directory]::Exists($entry)) { $n += Copy-PcSetupTree $entry $target }
        else { [IO.File]::Copy($entry, $target, $true); $n++ }
    }
    $n
}

function Import-PcSetupSaves([string]$SourceDataDir, [string]$DestDataDir) {
    # Copies story saves (and storage, when present) from SourceDataDir into DestDataDir
    # after moving the current saves aside.
    $title = Get-PcSetupTitleId
    $srcRoot = Resolve-SaveDataDir $SourceDataDir
    if ($null -eq $srcRoot) { $srcRoot = $SourceDataDir }
    $from = [IO.Path]::Combine($srcRoot, $title, "saves")
    if (-not [IO.Directory]::Exists($from)) { throw "No saves in $SourceDataDir" }
    $titleDir = [IO.Path]::Combine($DestDataDir, $title)
    if (-not [IO.Directory]::Exists($titleDir)) { [void](New-Item -ItemType Directory -Force -Path $titleDir) }
    $to = [IO.Path]::Combine($titleDir, "saves")
    $note = ""
    $stamp = { [datetime]::UtcNow.ToString("yyyyMMdd-HHmmss-fff") }
    # All or nothing: everything is copied into staging folders first; only when that worked are the
    # current folders moved aside and the staged ones put in their place. A failure at any point
    # leaves the saves as they were (staging removed, anything already moved aside moved back).
    $id = & $stamp
    $fromStorage = [IO.Path]::Combine($srcRoot, $title, "storage")
    $toStorage = [IO.Path]::Combine($titleDir, "storage")
    $stageSaves = [IO.Path]::Combine($titleDir, "saves-importing-$id")
    $stageStorage = [IO.Path]::Combine($titleDir, "storage-importing-$id")
    $moved = New-Object System.Collections.Generic.List[object]   # @(backup, original)
    $placed = New-Object System.Collections.Generic.List[string]
    try {
        $copied = Copy-PcSetupTree $from $stageSaves
        $hasStorage = [IO.Directory]::Exists($fromStorage)
        if ($hasStorage) { $copied += Copy-PcSetupTree $fromStorage $stageStorage }
        if ([IO.Directory]::Exists($to)) {
            $backup = [IO.Path]::Combine($titleDir, "saves-backup-$id")
            [IO.Directory]::Move($to, $backup)
            $moved.Add(@($backup, $to))
            $note = " Your previous saves were kept in $backup."
        }
        [IO.Directory]::Move($stageSaves, $to)
        $placed.Add($to)
        if ($hasStorage) {
            if ([IO.Directory]::Exists($toStorage)) {
                $backup = [IO.Path]::Combine($titleDir, "storage-backup-$id")
                [IO.Directory]::Move($toStorage, $backup)
                $moved.Add(@($backup, $toStorage))
                $note += " Previous storage kept in $backup."
            }
            [IO.Directory]::Move($stageStorage, $toStorage)
            $placed.Add($toStorage)
        }
    } catch {
        $why = $_.Exception.Message
        foreach ($dir in $placed) { try { [IO.Directory]::Delete($dir, $true) } catch { } }
        foreach ($m in $moved) { try { [IO.Directory]::Move([string]$m[0], [string]$m[1]) } catch { } }
        foreach ($dir in $stageSaves, $stageStorage) { try { if ([IO.Directory]::Exists($dir)) { [IO.Directory]::Delete($dir, $true) } } catch { } }
        throw "The import failed and your saves were left as they were: $why"
    }
    "Imported $copied save files.$note"
}
