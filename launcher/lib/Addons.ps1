# lib/Addons.ps1: the frame generation add-ons a user puts beside rebar.exe (reference
# frame-generation.md): OptiScaler and MFG Unlocker. They are found as rebar.exe finds them
# (apps\rebar\src\fgtools.rs): by the version resource's ProductName / OriginalFilename, never by the
# file's name, since dxgi.dll and winmm.dll are proxy names any mod uses. OptiScaler is set up from a
# folder (or .zip) the user downloaded, its OptiScaler.ini gets the lines the guide gives for rebar,
# and both can be taken out again. MFG Unlocker and Streamline are downloaded by get-runtimes.ps1
# (the Runtimes panel). Functions only; ASCII only.

function Get-OptiScalerNames {
    # The names OptiScaler is installed under beside a program (fgtools.rs OPTISCALER_NAMES).
    @("dxgi.dll", "winmm.dll", "version.dll", "dbghelp.dll", "d3d12.dll", "wininet.dll", "winhttp.dll", "OptiScaler.dll", "OptiScaler.asi")
}

function Get-OptiScalerRecordName { "rebar-optiscaler-files.txt" }   # what the launcher copied in, for Remove

function Get-AddonTool([string]$Path) {
    # "optiscaler", "mfg" or "" for the file at $Path, by its version resource (as fgtools.rs classify).
    if ([string]$Path -eq "" -or -not [IO.File]::Exists($Path)) { return "" }
    try { $v = [Diagnostics.FileVersionInfo]::GetVersionInfo($Path) } catch { return "" }
    $product = ([string]$v.ProductName).Trim()
    $original = ([string]$v.OriginalFilename).Trim()
    if ($product -ieq "MFG Unlocker" -or $original -ieq "MFGUnlocker.dll") { return "mfg" }
    if ($product -ieq "OptiScaler" -or $original -ieq "OptiScaler.dll") { return "optiscaler" }
    ""
}

function Get-AddonVersion([string]$Path) {
    try { $v = [Diagnostics.FileVersionInfo]::GetVersionInfo($Path); $t = ([string]$v.ProductVersion).Trim(); if ($t -eq "") { $t = ([string]$v.FileVersion).Trim() }; $t } catch { "" }
}

function Get-MfgUnlockerDirs([string]$ExeDir, [string]$RebarHome = "") {
    # Where rebar.exe looks for MFG Unlocker: beside it, mfg\ beside it, mfg\ of its parent folder,
    # and %LOCALAPPDATA%\rebar\{mfg,mfg-unlocker}.
    if ($RebarHome -eq "") { $RebarHome = Get-RebarHomeDir }
    $dirs = New-Object System.Collections.Generic.List[string]
    if ($ExeDir -ne "") {
        $dirs.Add($ExeDir); $dirs.Add([IO.Path]::Combine($ExeDir, "mfg"))
        $parent = [IO.Path]::GetDirectoryName($ExeDir)
        if ([string]$parent -ne "") { $dirs.Add([IO.Path]::Combine($parent, "mfg")) }
    }
    if ($RebarHome -ne "") { $dirs.Add([IO.Path]::Combine($RebarHome, "mfg")); $dirs.Add([IO.Path]::Combine($RebarHome, "mfg-unlocker")) }
    $dirs.ToArray()
}

function Read-OptiScalerIniText([string]$Text) {
    # What OptiScaler.ini says of frame generation (fgtools.rs parse_ini): sections and keys without
    # regard to case; auto and an empty value are not set (""). Enabled, Input, Output, Interpolation,
    # Upscaler (Dx12Upscaler), PresetOverride (true when RenderPresetOverride is true).
    $o = [ordered]@{ Enabled = ""; Input = ""; Output = ""; Interpolation = ""; Upscaler = ""; PresetOverride = $false }
    $section = ""; $xeCount = ""; $dgCount = ""
    foreach ($raw in @($Text -split "`r?`n")) {
        $line = $raw.Trim().TrimStart([char]0xFEFF)
        if ($line -eq "" -or $line.StartsWith(";") -or $line.StartsWith("#")) { continue }
        if ($line.StartsWith("[")) { $section = (($line.Substring(1) -split '\]', 2)[0]).Trim().ToLowerInvariant(); continue }
        $at = $line.IndexOf("="); if ($at -lt 1) { continue }
        $key = $line.Substring(0, $at).Trim().ToLowerInvariant()
        $value = $line.Substring($at + 1).Trim().ToLowerInvariant()
        if ($value -eq "" -or $value -eq "auto") { continue }
        switch ("$section/$key") {
            "framegen/enabled" { $o.Enabled = $value }
            "framegen/fginput" { $o.Input = $value }
            "framegen/fgoutput" { $o.Output = $value }
            "xefg/interpolationcount" { $xeCount = $value }
            "dlssg/interpolationcount" { $dgCount = $value }
            "upscalers/dx12upscaler" { $o.Upscaler = $value }
            "dlss/renderpresetoverride" { $o.PresetOverride = ($value -eq "true" -or $value -eq "1") }
        }
    }
    # The count of the output that is set (the DLSS-G output reads [DLSSG], XeFG reads [XeFG]); else whichever was written.
    $o.Interpolation = if ($o.Output -eq "dlssg") { if ($dgCount -ne "") { $dgCount } else { $xeCount } } elseif ($xeCount -ne "") { $xeCount } else { $dgCount }
    [pscustomobject]$o
}

function Get-OptiScalerRoute($Ini) {
    # "streamline" (it answers for DLSS-G behind Streamline: rebar's Streamline backend feeds it),
    # "own" (it takes its inputs elsewhere and presents the frames itself) or "off" (fgtools.rs Route).
    if ($null -eq $Ini) { return "off" }
    $named = { param($v) $v -ne "" -and $v -ne "nofg" }
    if ([string]$Ini.Enabled -eq "false" -or [string]$Ini.Enabled -eq "0") { return "off" }
    if (-not ((& $named ([string]$Ini.Input)) -and (& $named ([string]$Ini.Output)))) { return "off" }
    if ([string]$Ini.Input -eq "dlssg" -or [string]$Ini.Input -eq "nukems") { return "streamline" }
    "own"
}

function Find-FrameGenAddons([string]$ExeDir, [string]$RebarHome = "") {
    # OptiScaler and MFG Unlocker as rebar.exe would find them for the rebar.exe in $ExeDir:
    # OptiScaler (its file, version, OptiScaler.ini and what it says), Mfg (file, version), and
    # Other (a dxgi.dll / winmm.dll beside rebar.exe that is neither: another mod's proxy).
    $r = [ordered]@{ ExeDir = $ExeDir; OptiScaler = ""; OptiScalerVersion = ""; OptiScalerIni = ""; Ini = $null; Route = "off"; Mfg = ""; MfgVersion = ""; Other = @() }
    if ($ExeDir -eq "" -or -not [IO.Directory]::Exists($ExeDir)) { return [pscustomobject]$r }
    $other = New-Object System.Collections.Generic.List[string]
    foreach ($n in @(Get-OptiScalerNames)) {
        $p = [IO.Path]::Combine($ExeDir, $n)
        if (-not [IO.File]::Exists($p)) { continue }
        $tool = Get-AddonTool $p
        if ($tool -eq "optiscaler" -and $r.OptiScaler -eq "") { $r.OptiScaler = $p; $r.OptiScalerVersion = Get-AddonVersion $p }
        elseif ($tool -eq "" -and ($n -eq "dxgi.dll" -or $n -eq "winmm.dll")) { $other.Add($p) }
    }
    if ($r.OptiScaler -ne "") {
        $ini = [IO.Path]::Combine($ExeDir, "OptiScaler.ini")
        if ([IO.File]::Exists($ini)) {
            $r.OptiScalerIni = $ini
            try { $r.Ini = Read-OptiScalerIniText ([IO.File]::ReadAllText($ini)) } catch { }
            $r.Route = Get-OptiScalerRoute $r.Ini
        }
    }
    foreach ($d in @(Get-MfgUnlockerDirs $ExeDir $RebarHome)) {
        if ($r.Mfg -ne "") { break }
        foreach ($n in @("winmm.dll", "MFGUnlocker.dll")) {
            $p = [IO.Path]::Combine($d, $n)
            if ((Get-AddonTool $p) -eq "mfg") { $r.Mfg = $p; $r.MfgVersion = Get-AddonVersion $p; break }
        }
    }
    $r.Other = $other.ToArray()
    [pscustomobject]$r
}

function Get-FrameGenAddonsText($Found) {
    # One line each for OptiScaler and MFG Unlocker, for the Frame gen panel.
    $opti = if ([string]$Found.OptiScaler -eq "") { "Not installed beside rebar.exe." }
        else {
            $v = if ([string]$Found.OptiScalerVersion -ne "") { " $($Found.OptiScalerVersion)" } else { "" }
            $where = [IO.Path]::GetFileName([string]$Found.OptiScaler)
            $what = switch ([string]$Found.Route) {
                "streamline" {
                    $n = if ([string]$Found.Ini.Interpolation -match '^\d+$') { [int]$Found.Ini.Interpolation + 1 } else { 2 }
                    "frame generation ${n}x on DLSS and Streamline (FGInput=$($Found.Ini.Input), FGOutput=$($Found.Ini.Output); MFG Unlocker loads as its plugin for 5x and 6x); rebar's DLSS frame generation at 2x is what it multiplies"
                }
                "own" {
                    if ([string]$Found.Ini.Input -eq "fsrfg" -and [string]$Found.Ini.Output -eq "xefg") {
                        $n = if ([string]$Found.Ini.Interpolation -match '^\d+$') { [int]$Found.Ini.Interpolation + 1 } else { 2 }
                        "takes rebar's FSR frame generation as its input and makes the frames with XeFG, ${n}x (MFG Unlocker loads as its plugin for 5x and 6x)"
                    } else { "makes frames from its own inputs (FGInput=$($Found.Ini.Input)): rebar's frame generation is not part of it" }
                }
                default { if ([string]$Found.OptiScalerIni -eq "") { "no OptiScaler.ini beside it: write one with Set up" } else { "its frame generation is off in OptiScaler.ini" } }
            }
            "OptiScaler$v as $where; $what."
        }
    $mfg = if ([string]$Found.Mfg -eq "") { "Not found where rebar.exe looks (beside it, mfg\, %LOCALAPPDATA%\rebar\mfg)." }
        else { "MFG Unlocker$(if ([string]$Found.MfgVersion -ne '') { ' ' + $Found.MfgVersion }) at $($Found.Mfg): rebar.exe uses it without the F10 switch." }
    $other = if (@($Found.Other).Count -gt 0) { "Another mod's proxy is beside rebar.exe: $((@($Found.Other) | ForEach-Object { [IO.Path]::GetFileName($_) }) -join ', ')." } else { "" }
    [pscustomobject]@{ OptiScaler = $opti; Mfg = $mfg; Other = $other }
}

function Set-IniKeyText([string]$Text, [string]$Section, [string]$Key, [string]$Value) {
    # $Text with "[Section] Key = Value" set, sections and keys without regard to case: the key's line
    # in its section is replaced, else the line goes at the end of the section, else the section is
    # added at the end. Every other line stays.
    $nl = if ($Text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $lines = New-Object System.Collections.Generic.List[string]
    if ($Text -ne "") { foreach ($l in @(($Text -replace "`r`n", "`n").TrimEnd("`n") -split "`n")) { $lines.Add($l) } }
    $line = "$Key = $Value"
    $start = -1; $end = $lines.Count
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $t = $lines[$i].Trim()
        if ($t.StartsWith("[")) {
            if ($start -ge 0) { $end = $i; break }
            if ((($t.Substring(1) -split '\]', 2)[0]).Trim() -ieq $Section) { $start = $i }
        }
    }
    if ($start -lt 0) {
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1].Trim() -ne "") { $lines.Add("") }
        $lines.Add("[$Section]"); $lines.Add($line)
        return ($lines -join $nl) + $nl
    }
    $last = $start
    for ($i = $start + 1; $i -lt $end; $i++) {
        $t = $lines[$i].Trim()
        if ($t -eq "" -or $t.StartsWith(";") -or $t.StartsWith("#")) { continue }
        $last = $i
        $at = $t.IndexOf("=")
        if ($at -ge 1 -and $t.Substring(0, $at).Trim() -ieq $Key) { $lines[$i] = $line; return ($lines -join $nl) + $nl }
    }
    $lines.Insert($last + 1, $line)
    ($lines -join $nl) + $nl
}

function Get-OptiScalerRouteLines([int]$Multiplier, [string]$Process = "rebar.exe") {
    # The DLSS and Streamline route: OptiScaler on DLSS and Streamline only (Dx12Upscaler=dlss, FGInput=DLSSG, FGOutput=DLSSG, FGNvngxReplacement=MFGUnlocker,
    # no nvngx replacement), the Streamline DLLs in OptiScaler\streamline\, MFG Unlocker loaded as its plugin (the DLSS-G provider
    # for 5x and 6x), InterpolationCount = multiplier - 1 (2x = 1 ... 6x = 5). Rebar's own frame generation is DLSS at 2x: it is the request OptiScaler multiplies (FGInput=DLSSG follows the game's DLSS-G). 1x is off.
    if ($Multiplier -le 1) { return , @("FrameGen", "Enabled", "false") }
    $m = [Math]::Min([Math]::Max($Multiplier, 2), 6)
    @(
        , @("FrameGen", "Enabled", "true")
        , @("Upscalers", "Dx12Upscaler", "dlss")
        , @("FrameGen", "FGInput", "DLSSG")
        , @("FrameGen", "FGOutput", "DLSSG")
        , @("FrameGen", "FGNvngxReplacement", "MFGUnlocker")
        , @("XeFG", "InterpolationCount", ($m - 1))
        , @("DLSSG", "InterpolationCount", ($m - 1))
        # Rebar's DLSS frame generation (Streamline) tags the HUD-less picture and the UI itself: OptiScaler uses those tags, so its UI and HUD-less detection stay on.
        , @("FrameGen", "DisableUI", "false")
        , @("FrameGen", "DisableHudless", "false")
        , @("OptiFG", "DisableHUDFix", "true")
        , @("Spoofing", "Dxgi", "false")
        , @("Plugins", "LoadAsiPlugins", "true")
        , @("ProcessFilter", "TargetProcessName", $Process)
        , @("Log", "LogToFile", "true")
        , @("Log", "LogLevel", "2")
    )
}

function Get-FrameGenIniLines([int]$Multiplier) {
    # The lines for the multiplier shown in the panel: 1x is frame generation off
    # (Enabled=false, the rest of the file stays); 2x to 6x are the XeFG route.
    Get-OptiScalerRouteLines $Multiplier
}

function Get-FrameGenMultiplierFromIni($Ini, [int]$Max = 6) {
    # The multiplier OptiScaler.ini is set to: 1 (off), 2..$Max;
    # 0 when it says nothing about frame generation yet.
    if ($null -eq $Ini) { return 0 }
    if ([string]$Ini.Enabled -eq "false" -or [string]$Ini.Enabled -eq "0") { return 1 }
    if ([string]$Ini.Interpolation -match '^\d+$') { return [Math]::Min([int]$Ini.Interpolation + 1, $Max) }
    0
}

function Set-OptiScalerForRebar([string]$IniPath, [int]$Multiplier) {
    # Writes the guide's lines into OptiScaler.ini (made when missing); the first time, the file as it
    # was is kept beside it as OptiScaler.ini.before-rebar. Returns the new text.
    $text = if ([IO.File]::Exists($IniPath)) { [IO.File]::ReadAllText($IniPath) } else { "" }
    $backup = "$IniPath.before-rebar"
    if ($text -ne "" -and -not [IO.File]::Exists($backup)) { [IO.File]::WriteAllText($backup, $text, (New-Object System.Text.UTF8Encoding $false)) }
    $new = $text
    foreach ($l in @(Get-FrameGenIniLines $Multiplier)) { $new = Set-IniKeyText $new $l[0] $l[1] $l[2] }
    # nvngx_dlss.dll beside rebar.exe is named outright, so OptiScaler finds it (it detects DLSS and the DLSS-capable GPU from it).
    $dlss = [IO.Path]::Combine([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($IniPath)), "nvngx_dlss.dll")
    if ($Multiplier -gt 1 -and [IO.File]::Exists($dlss)) { $new = Set-IniKeyText $new "Libraries" "NvngxDlssPath" $dlss }
    [IO.File]::WriteAllText($IniPath, $new, (New-Object System.Text.UTF8Encoding $false))
    $new
}

function Find-OptiScalerSource([string]$Dir) {
    # The folder of OptiScaler.dll in a downloaded, unpacked release (the folder itself or one below
    # it); "" when there is none.
    if ($Dir -eq "" -or -not [IO.Directory]::Exists($Dir)) { return "" }
    $here = [IO.Path]::Combine($Dir, "OptiScaler.dll")
    if ((Get-AddonTool $here) -eq "optiscaler") { return $Dir }
    foreach ($sub in @(Get-ChildItem -LiteralPath $Dir -Directory -ErrorAction SilentlyContinue)) {
        $p = [IO.Path]::Combine($sub.FullName, "OptiScaler.dll")
        if ((Get-AddonTool $p) -eq "optiscaler") { return $sub.FullName }
    }
    ""
}

function Copy-AddonFile([string]$From, [string]$To) {
    # Copies one file over another. The same bytes are left alone. A file that is in use (rebar.exe loads
    # OptiScaler's DLLs, and the launcher is rebar.exe too) cannot be overwritten, but Windows lets it be renamed:
    # the old one becomes <name>.rebar-old (deleted at the next install or removal) and the new one takes its place.
    if ([IO.File]::Exists($To)) {
        if (([IO.FileInfo]$From).Length -eq ([IO.FileInfo]$To).Length -and (Get-RebarFileSha256 $From) -eq (Get-RebarFileSha256 $To)) { return }
    } else {
        $parent = [IO.Path]::GetDirectoryName($To)
        if (-not [IO.Directory]::Exists($parent)) { [void][IO.Directory]::CreateDirectory($parent) }
    }
    try { [IO.File]::Copy($From, $To, $true); return } catch [System.IO.IOException] { if (-not [IO.File]::Exists($To)) { throw } }
    $old = "$To.rebar-old"
    if ([IO.File]::Exists($old)) { try { [IO.File]::Delete($old) } catch { throw "Could not replace $([IO.Path]::GetFileName($To)): it is in use and an older copy is stuck too. Close the game and rebar.exe, then try again." } }
    [IO.File]::Move($To, $old)
    [IO.File]::Copy($From, $To, $true)
}

function Copy-AddonTree([string]$From, [string]$To) {
    foreach ($f in @(Get-ChildItem -LiteralPath $From -Recurse -Force -File)) {
        $rel = $f.FullName.Substring($From.TrimEnd("\").Length).TrimStart("\")
        Copy-AddonFile $f.FullName ([IO.Path]::Combine($To, $rel))
    }
}

function Remove-AddonLeftovers([string]$ExeDir) {
    # The <name>.rebar-old copies a replaced in-use file left behind, once nothing holds them.
    foreach ($f in @(Get-ChildItem -LiteralPath $ExeDir -Recurse -Force -File -Filter "*.rebar-old" -ErrorAction SilentlyContinue)) {
        try { [IO.File]::Delete($f.FullName) } catch { }
    }
}

function Install-OptiScaler([string]$Source, [string]$ExeDir) {
    # Copies an OptiScaler release (a folder, or a .zip) into the folder of rebar.exe as the guide says:
    # everything in it, with OptiScaler.dll as dxgi.dll. Refuses when dxgi.dll there is another mod's,
    # and keeps an OptiScaler.ini already there. Records the files it put there for Remove-OptiScaler.
    # Returns @{ Ok; Message; Files }.
    $fail = { param($m) [pscustomobject]@{ Ok = $false; Message = $m; Files = @() } }
    if ($ExeDir -eq "" -or -not [IO.Directory]::Exists($ExeDir)) { return (& $fail "No rebar.exe is selected, so there is no folder to put OptiScaler in.") }
    $temp = ""
    try {
        if ([IO.File]::Exists($Source) -and $Source -match '(?i)\.zip$') {
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $temp = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-optiscaler-" + [Guid]::NewGuid().ToString("N"))
            [IO.Compression.ZipFile]::ExtractToDirectory($Source, $temp)
            $Source = $temp
        } elseif ([IO.File]::Exists($Source) -and $Source -match '(?i)\.7z$') {
            return (& $fail "OptiScaler's releases are .7z archives, which Windows cannot open by itself. Unpack it with 7-Zip (or Windows 11's Extract All), then pick the unpacked folder.")
        }
        $from = Find-OptiScalerSource $Source
        if ($from -eq "") { return (& $fail "No OptiScaler.dll (with OptiScaler's version resource) in $Source or a folder in it. Pick the folder the release unpacked to.") }
        $dxgi = [IO.Path]::Combine($ExeDir, "dxgi.dll")
        if ([IO.File]::Exists($dxgi) -and (Get-AddonTool $dxgi) -ne "optiscaler") { return (& $fail "$dxgi is already there and is not OptiScaler (another mod uses that name). Take it out first.") }
        Remove-AddonLeftovers $ExeDir
        $copied = New-Object System.Collections.Generic.List[string]
        foreach ($item in @(Get-ChildItem -LiteralPath $from -Force)) {
            $name = $item.Name
            if ($name -ieq "OptiScaler.dll") { $name = "dxgi.dll" }
            if ($name -match '(?i)^(setup_.*\.(bat|sh|ps1)|remove_optiscaler.*|!! README.*)$') { continue }   # its own setup scripts are not needed
            $dest = [IO.Path]::Combine($ExeDir, $name)
            if ($item.PSIsContainer) {
                Copy-AddonTree $item.FullName $dest
                $copied.Add($name + "\")
            } else {
                if ($name -ieq "OptiScaler.ini" -and [IO.File]::Exists($dest)) { continue }   # the user's settings stay
                Copy-AddonFile $item.FullName $dest
                $copied.Add($name)
            }
        }
        $record = [IO.Path]::Combine($ExeDir, (Get-OptiScalerRecordName))
        $previous = if ([IO.File]::Exists($record)) { @([IO.File]::ReadAllLines($record)) } else { @() }
        [IO.File]::WriteAllLines($record, [string[]]@(@($previous) + @($copied) | Where-Object { $_ -ne "" } | Select-Object -Unique))
        [pscustomobject]@{ Ok = $true; Message = "OptiScaler copied into $ExeDir ($($copied.Count) items; OptiScaler.dll as dxgi.dll)."; Files = $copied.ToArray() }
    } catch {
        & $fail "Could not copy OptiScaler: $($_.Exception.Message)"
    } finally {
        if ($temp -ne "" -and [IO.Directory]::Exists($temp)) { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Remove-AddonPath([string]$Path) {
    # Deletes a file or folder. One that is in use (the launcher is rebar.exe, which loads OptiScaler's dxgi.dll and DLLs, and
    # Windows refuses to delete a loaded DLL) is renamed to <name>.rebar-old instead, which stops it being loaded;
    # Remove-AddonLeftovers deletes it once nothing holds it.
    if ([IO.Directory]::Exists($Path)) {
        try { [IO.Directory]::Delete($Path, $true); return } catch { }
        foreach ($f in @(Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction SilentlyContinue)) { Remove-AddonPath $f.FullName }
        try { [IO.Directory]::Delete($Path, $true) } catch { }
        return
    }
    if (-not [IO.File]::Exists($Path)) { return }
    try { [IO.File]::Delete($Path); return } catch { }
    $old = "$Path.rebar-old"
    if ([IO.File]::Exists($old)) { try { [IO.File]::Delete($old) } catch { } }
    try { [IO.File]::Move($Path, $old) } catch { throw "Could not remove $([IO.Path]::GetFileName($Path)): it is in use. Close the game and any other rebar.exe, then try again." }
}

function Remove-OptiScaler([string]$ExeDir) {
    # Takes OptiScaler out of the folder of rebar.exe: what the launcher recorded putting there, else
    # the guide's list (the OptiScaler proxy, OptiScaler.ini, Intel's XeSS / XeLL files and
    # D3D12_Optiscaler\). Only a proxy that is OptiScaler is deleted. Returns the names removed.
    $removed = New-Object System.Collections.Generic.List[string]
    if ($ExeDir -eq "" -or -not [IO.Directory]::Exists($ExeDir)) { return $removed.ToArray() }
    $record = [IO.Path]::Combine($ExeDir, (Get-OptiScalerRecordName))
    $names = if ([IO.File]::Exists($record)) { @([IO.File]::ReadAllLines($record) | Where-Object { $_.Trim() -ne "" }) }
        else { @("OptiScaler.ini", "libxess_fg.dll", "libxell.dll", "libxess.dll", "D3D12_Optiscaler\") }
    foreach ($n in @(Get-OptiScalerNames)) {
        $p = [IO.Path]::Combine($ExeDir, $n)
        if ((Get-AddonTool $p) -eq "optiscaler") { Remove-AddonPath $p; $removed.Add($n) }
    }
    foreach ($n in $names) {
        $isDir = $n.EndsWith("\")
        $p = [IO.Path]::Combine($ExeDir, $n.TrimEnd("\"))
        if (@(Get-OptiScalerNames) -contains $n) { continue }   # proxies: only by their version resource, above
        if ($isDir -and [IO.Directory]::Exists($p)) { Remove-AddonPath $p; $removed.Add($n) }
        elseif (-not $isDir -and [IO.File]::Exists($p)) { Remove-AddonPath $p; $removed.Add($n) }
    }
    # OptiScaler\streamline\ goes with the OptiScaler\ folder (it is part of what OptiScaler loads).
    $plug = Get-OptiScalerMfgPluginPath $ExeDir
    if ([IO.File]::Exists($plug)) { Remove-AddonPath $plug; $removed.Add("OptiScaler\plugins\MFGUnlocker.asi") }
    if ([IO.File]::Exists($record)) { Remove-Item -LiteralPath $record -Force }
    Remove-AddonLeftovers $ExeDir
    $removed.ToArray()
}

function Remove-MfgUnlocker([string]$ExeDir, [string]$RebarHome = "") {
    # Deletes every MFG Unlocker rebar.exe would find (by its version resource). Returns the paths.
    $removed = New-Object System.Collections.Generic.List[string]
    foreach ($d in @(Get-MfgUnlockerDirs $ExeDir $RebarHome)) {
        foreach ($n in @("winmm.dll", "MFGUnlocker.dll")) {
            $p = [IO.Path]::Combine($d, $n)
            if ((Get-AddonTool $p) -eq "mfg") { Remove-Item -LiteralPath $p -Force; $removed.Add($p) }
        }
    }
    $removed.ToArray()
}

function Find-ReferenceDoc([string]$Name, [string]$AppRoot = "") {
    # A larp document packed under reference\ (or in the repository's docs\); "" when it is not there.
    foreach ($d in @(Get-ReferenceDirs $AppRoot) + @([IO.Path]::GetFullPath([IO.Path]::Combine($(if ($AppRoot -ne "") { $AppRoot } else { Get-LauncherDir }), "..\docs")))) {
        $p = [IO.Path]::Combine([string]$d, $Name)
        if ([IO.File]::Exists($p)) { return $p }
    }
    ""
}

# ---------------------------------------------------------------- OptiScaler: one-click download

function Get-OptiScalerLatestAsset {
    # The newest stable OptiScaler release's archive on github.com/optiscaler/OptiScaler: Tag, Name, Url,
    # Size, Sha256 (GitHub's own digest of the asset, which the download is checked against). $null when
    # the release has no archive with a digest. Throws when GitHub cannot be reached.
    $headers = @{ "User-Agent" = (Get-RebarUpdateUserAgent); "Accept" = "application/vnd.github+json" }
    $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/optiscaler/OptiScaler/releases/latest" -Headers $headers -TimeoutSec 20 -ErrorAction Stop
    $tag = [string](Get-CatalogProp $rel "tag_name" "")
    foreach ($a in @(Get-CatalogProp $rel "assets" @())) {
        if ($null -eq $a) { continue }
        $name = [string](Get-CatalogProp $a "name" "")
        if ($name -notmatch '(?i)^optiscaler_[^\\/]*\.(7z|zip)$') { continue }
        $url = [string](Get-CatalogProp $a "browser_download_url" "")
        $size = [long](Get-CatalogProp $a "size" 0)
        $digest = [string](Get-CatalogProp $a "digest" "")
        if ($url -notmatch '^https://github\.com/optiscaler/OptiScaler/releases/download/' -or $size -le 0 -or $size -gt 419430400) { continue }
        if ($digest -notmatch '(?i)^sha256:([0-9a-f]{64})$') { continue }
        return [pscustomobject]@{ Tag = $tag; Name = $name; Url = $url; Size = $size; Sha256 = $Matches[1].ToLowerInvariant() }
    }
    $null
}

function Get-OptiScalerPinnedAsset {
    # The OptiScaler build the working Rebar/Vodka frame generation setup was made with (tpheremk/frame-generation-but-better):
    # OptiScaler v10 nightly 20261217. Pinned by SHA-256 (and size), so what is installed is exactly what that setup uses.
    [pscustomobject]@{
        Tag = "v10.0.0-pre1 (nightly 20261217)"
        Name = "OptiScaler_v10.0.0-pre1_20261217_ce7aba6e.7z"
        Url = "https://github.com/optiscaler/OptiScaler-nightly/releases/download/nightly-20261217/OptiScaler_v10.0.0-pre1_20261217_ce7aba6e.7z"
        Size = [long]72954575
        Sha256 = "05fbbbf55aa8dc65725246da984630ff318c25083fb79634090add4b899975df"
    }
}

function Save-VerifiedAsset($Asset, [string]$Dir) {
    # Downloads $Asset into $Dir and checks its SHA-256. Returns the file's path; throws when it cannot.
    $file = [IO.Path]::Combine($Dir, [IO.Path]::GetFileName([string]$Asset.Name))
    $ProgressPreference = "SilentlyContinue"
    Invoke-WebRequest -Uri $Asset.Url -OutFile $file -Headers @{ "User-Agent" = (Get-RebarUpdateUserAgent) } -UseBasicParsing -TimeoutSec 1800 -ErrorAction Stop
    if (-not (Get-RebarFileSha256 $file).Equals([string]$Asset.Sha256, [StringComparison]::OrdinalIgnoreCase)) { throw "The download is not the $($Asset.Tag) release (SHA-256 differs)." }
    $file
}

function Get-MfgUnlockerPinnedAsset {
    # MFG Unlocker as the working setup uses it (dashdogy/MFG-Unlocker v1.7.3), pinned by SHA-256.
    [pscustomobject]@{
        Tag = "v1.7.3"
        Name = "MFGUnlocker-v1.7.3.zip"
        Url = "https://github.com/dashdogy/MFG-Unlocker/releases/download/v1.7.3/MFGUnlocker-v1.7.3.zip"
        Size = [long]5365303
        Sha256 = "004A22747FD00AA0EA906B5D9A6F2F7EF35578631B7F3849DA73CBA811CD1222"
    }
}

function Get-OptiScalerMfgPluginPath([string]$ExeDir) { [IO.Path]::Combine($ExeDir, "OptiScaler\plugins\MFGUnlocker.asi") }

function Install-OptiScalerMfgPlugin([string]$ExeDir) {
    # MFG Unlocker is part of OptiScaler here: 5x and 6x work with nothing else to install. Puts it where OptiScaler loads
    # plugins from (OptiScaler\plugins\MFGUnlocker.asi, with [Plugins] LoadAsiPlugins = true), downloading the pinned release
    # (SHA-256 checked) unless it is already there. Returns @{ Ok; Message }.
    if ($ExeDir -eq "" -or -not [IO.Directory]::Exists($ExeDir)) { return [pscustomobject]@{ Ok = $false; Message = "No rebar.exe folder." } }
    $plugin = Get-OptiScalerMfgPluginPath $ExeDir
    if ([IO.File]::Exists($plugin)) { return [pscustomobject]@{ Ok = $true; Message = "MFG Unlocker is already loaded by OptiScaler (OptiScaler\plugins\MFGUnlocker.asi)." } }
    $work = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-mfg-dl-" + [Guid]::NewGuid().ToString("N"))
    try {
        [void][IO.Directory]::CreateDirectory($work)
        $zip = Save-VerifiedAsset (Get-MfgUnlockerPinnedAsset) $work
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $dll = [IO.Path]::Combine($work, "MFGUnlocker.dll")
        $arc = [IO.Compression.ZipFile]::OpenRead($zip)
        try {
            $entry = $arc.GetEntry("MFGUnlocker.dll")
            if ($null -eq $entry) { return [pscustomobject]@{ Ok = $false; Message = "The MFG Unlocker download has no MFGUnlocker.dll." } }
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $dll, $true)
        } finally { $arc.Dispose() }
        [void](Install-MfgPlugin $ExeDir $dll)
        [pscustomobject]@{ Ok = $true; Message = "MFG Unlocker $((Get-MfgUnlockerPinnedAsset).Tag) downloaded, checked and loaded by OptiScaler as a plugin, so 5x and 6x work." }
    } catch {
        [pscustomobject]@{ Ok = $false; Message = "Could not set up MFG Unlocker for OptiScaler: $($_.Exception.Message)" }
    } finally {
        if ([IO.Directory]::Exists($work)) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Install-MfgPlugin([string]$ExeDir, [string]$MfgDll) {
    # 5x and 6x: XeFG stops at 4x, MFG Unlocker lifts it. It is loaded by OptiScaler as a plugin (Plugins LoadAsiPlugins), so
    # MFGUnlocker.dll goes in as OptiScaler\plugins\MFGUnlocker.asi. Returns the path, or "" when there is no DLL to copy.
    if ($MfgDll -eq "" -or -not [IO.File]::Exists($MfgDll)) { return "" }
    $to = [IO.Path]::Combine($ExeDir, "OptiScaler\plugins\MFGUnlocker.asi")
    Copy-AddonFile $MfgDll $to
    $to
}

function Get-OptiScalerNvidiaFiles {
    # What OptiScaler's DLSS-G output reads from OptiScaler\streamline\ (OptiScaler.ini: "dlssg - requires streamline dlls inside
    # 'OptiScaler/streamline' folder + nvngx_dlssg.dll"): Streamline's core (sl.interposer.dll, sl.common.dll), its DLSS frame
    # generation plugin (sl.dlss_g.dll) with the reflex and pcl plugins frame generation uses, and NVIDIA's DLSS frame generation
    # model. Not sl.dlss.dll, nvngx_dlss.dll or nvngx_dlssnr.dll: OptiScaler does the upscaling itself.
    # nvngx_dlss.dll is the exception: OptiScaler looks for it beside rebar.exe, and without it reports no DLSS and no
    # DLSS-capable GPU (an RTX card included), see Get-OptiScalerNvidiaPath.
    @("sl.interposer.dll", "sl.common.dll", "sl.dlss_g.dll", "sl.reflex.dll", "sl.pcl.dll", "nvngx_dlssg.dll", "nvngx_dlss.dll")
}

function Get-OptiScalerStreamlineDir([string]$ExeDir) { [IO.Path]::Combine($ExeDir, "OptiScaler\streamline") }

function Get-OptiScalerNvidiaPath([string]$ExeDir, [string]$Name) {
    # Where one of those files goes: nvngx_dlss.dll (and nvngx_dlssd.dll, ray reconstruction) beside rebar.exe, the rest in OptiScaler\streamline\.
    if ($Name -like "nvngx_dlss.dll" -or $Name -like "nvngx_dlssd.dll") { return [IO.Path]::Combine($ExeDir, $Name) }
    [IO.Path]::Combine((Get-OptiScalerStreamlineDir $ExeDir), $Name)
}

function Get-OptiScalerNvidiaMissing([string]$ExeDir) {
    @(Get-OptiScalerNvidiaFiles | Where-Object { -not [IO.File]::Exists((Get-OptiScalerNvidiaPath $ExeDir $_)) })
}

function Get-OptiScalerNvidiaSourceDirs([string]$ExeDir) {
    # Folders Rebar's own downloads leave these files in (so nothing is downloaded twice).
    $dirs = New-Object System.Collections.Generic.List[string]
    foreach ($d in @([IO.Path]::Combine($ExeDir, "dlss"), [IO.Path]::Combine($ExeDir, "streamline"))) { $dirs.Add($d) }
    try {
        $h = [string](Get-RebarHomeDir)
        if ($h -ne "") { foreach ($s in @("dlss", "streamline")) { $dirs.Add([IO.Path]::Combine($h, $s)) } }
    } catch { }
    $dirs.ToArray()
}

function Invoke-OptiScalerNvidiaFetch([string]$ExeDir, [string]$To) {
    # Downloads NVIDIA's Streamline SDK files into the folder $To with Rebar's own get-nvidia-dlss.ps1 (NVIDIA's GitHub release;
    # every DLL is checked against its SHA-256 and NVIDIA's signature). It takes all eight of its DLLs: the caller keeps the ones
    # OptiScaler needs. Returns @{ Ok; Message }.
    $runtimes = ""
    try { $runtimes = [string](Find-RuntimesScript) } catch { }
    $script = if ($runtimes -ne "") { [IO.Path]::Combine([IO.Path]::GetDirectoryName($runtimes), "get-nvidia-dlss.ps1") } else { "" }
    if ($script -eq "" -or -not [IO.File]::Exists($script)) { return [pscustomobject]@{ Ok = $false; Message = "get-nvidia-dlss.ps1 was not found, so Streamline could not be downloaded." } }
    $log = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-nvidia-dl-" + [Guid]::NewGuid().ToString("N") + ".log")
    try {
        $argText = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script`" -ExeDir `"$ExeDir`" -To `"$To`" -Force"
        $p = Start-Process -FilePath "powershell.exe" -ArgumentList $argText -WindowStyle Hidden -PassThru -Wait -RedirectStandardOutput $log -RedirectStandardError ($log + ".err")
        $code = [int]$p.ExitCode
        if ($code -eq 0) { return [pscustomobject]@{ Ok = $true; Message = "" } }
        $tail = ""
        if ([IO.File]::Exists($log)) { $tail = (@(Get-Content -LiteralPath $log -Tail 3 -ErrorAction SilentlyContinue) -join " ").Trim() }
        [pscustomobject]@{ Ok = $false; Message = "The Streamline download ended with exit code $code. $tail".Trim() }
    } catch {
        [pscustomobject]@{ Ok = $false; Message = "Could not download Streamline: $($_.Exception.Message)" }
    } finally {
        foreach ($f in @($log, ($log + ".err"))) { if ([IO.File]::Exists($f)) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue } }
    }
}

function Remove-OptiScalerStrayNvidiaFiles([string]$ExeDir, [string[]]$SourceDirs) {
    # An earlier launcher put these NVIDIA files straight beside rebar.exe. OptiScaler reads them from OptiScaler\streamline\, and
    # loose Streamline DLLs beside the program are not wanted: a copy that is byte for byte one of Rebar's own is taken away.
    foreach ($n in @("sl.interposer.dll", "sl.common.dll", "sl.dlss.dll", "sl.dlss_g.dll", "sl.reflex.dll", "sl.pcl.dll", "nvngx_dlssg.dll", "nvngx_dlssnr.dll")) {
        $loose = [IO.Path]::Combine($ExeDir, $n)
        if (-not [IO.File]::Exists($loose)) { continue }
        $hash = Get-RebarFileSha256 $loose
        foreach ($d in @($SourceDirs)) {
            $own = [IO.Path]::Combine([string]$d, $n)
            if ([IO.File]::Exists($own) -and (Get-RebarFileSha256 $own) -eq $hash) { try { Remove-AddonPath $loose } catch { }; break }
        }
    }
}

function Install-OptiScalerNvidiaFiles([string]$ExeDir) {
    # OptiScaler's DLSS-G output gets the Streamline DLLs it loads (and nvngx_dlssg.dll) in OptiScaler\streamline\ beside
    # rebar.exe: only those (Get-OptiScalerNvidiaFiles), not all of the SDK. Taken from Rebar's dlss\ and streamline\ folders when
    # they hold them, else downloaded from NVIDIA. Returns @{ Ok; Message }.
    if ($ExeDir -eq "" -or -not [IO.Directory]::Exists($ExeDir)) { return [pscustomobject]@{ Ok = $false; Message = "No rebar.exe folder." } }
    $dest = Get-OptiScalerStreamlineDir $ExeDir
    $stage = ""
    try {
        $sources = @(Get-OptiScalerNvidiaSourceDirs $ExeDir)
        Remove-OptiScalerStrayNvidiaFiles $ExeDir $sources
        $copied = 0
        foreach ($n in @(Get-OptiScalerNvidiaMissing $ExeDir)) {
            foreach ($d in $sources) {
                $from = [IO.Path]::Combine($d, $n)
                if ([IO.File]::Exists($from)) { Copy-AddonFile $from (Get-OptiScalerNvidiaPath $ExeDir $n); $copied++; break }
            }
        }
        # Ray reconstruction's nvngx_dlssd.dll beside rebar.exe too, when Rebar has it (it is its own download, not fetched here).
        $dlssdTo = Get-OptiScalerNvidiaPath $ExeDir "nvngx_dlssd.dll"
        if (-not [IO.File]::Exists($dlssdTo)) {
            foreach ($d in $sources) { $from = [IO.Path]::Combine($d, "nvngx_dlssd.dll"); if ([IO.File]::Exists($from)) { Copy-AddonFile $from $dlssdTo; $copied++; break } }
        }
        $missing = @(Get-OptiScalerNvidiaMissing $ExeDir)
        if ($missing.Count -eq 0) {
            $text = if ($copied -gt 0) { "Streamline's DLLs and nvngx_dlssg.dll copied into OptiScaler\streamline\, and nvngx_dlss.dll beside rebar.exe, from Rebar's own folders ($copied files)." } else { "OptiScaler\streamline\ and rebar.exe's folder already have Streamline's DLLs, nvngx_dlssg.dll and nvngx_dlss.dll." }
            return [pscustomobject]@{ Ok = $true; Message = $text }
        }
        $stage = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-nvidia-stage-" + [Guid]::NewGuid().ToString("N"))
        [void][IO.Directory]::CreateDirectory($stage)
        $r = Invoke-OptiScalerNvidiaFetch $ExeDir $stage
        foreach ($n in $missing) {
            $from = [IO.Path]::Combine($stage, $n)
            if ([IO.File]::Exists($from)) { Copy-AddonFile $from (Get-OptiScalerNvidiaPath $ExeDir $n) }
        }
        $missing = @(Get-OptiScalerNvidiaMissing $ExeDir)
        if ($missing.Count -gt 0) {
            $why = if ($r.Message -ne "") { $r.Message } else { "These were not there afterwards: $($missing -join ', ')." }
            return [pscustomobject]@{ Ok = $false; Message = "Streamline and the NVIDIA files OptiScaler looks for are not all in place yet. $why" }
        }
        [pscustomobject]@{ Ok = $true; Message = "Streamline 2.14.16 downloaded, checked and put in OptiScaler\streamline\, with nvngx_dlss.dll beside rebar.exe ($(@(Get-OptiScalerNvidiaFiles).Count) files: only what OptiScaler loads)." }
    } catch {
        [pscustomobject]@{ Ok = $false; Message = "Could not set up Streamline for OptiScaler: $($_.Exception.Message)" }
    } finally {
        if ($stage -ne "" -and [IO.Directory]::Exists($stage)) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Expand-OptiScalerArchive([string]$Archive, [string]$Dest) {
    # Unpacks the release into $Dest. A .zip uses .NET; a .7z uses the tar.exe that ships with Windows 10 and
    # 11 (libarchive reads 7z; it refuses paths that climb out of the folder). Throws with the reason.
    [void][IO.Directory]::CreateDirectory($Dest)
    if ($Archive -match '(?i)\.zip$') {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::ExtractToDirectory($Archive, $Dest)
        return
    }
    $tar = [IO.Path]::Combine([string]$env:SystemRoot, "System32\tar.exe")
    if (-not [IO.File]::Exists($tar)) { throw "Windows' tar.exe was not found, so the .7z release cannot be unpacked. Unpack it with 7-Zip and use Install from folder." }
    $out = & $tar -xf $Archive -C $Dest 2>&1
    if ($LASTEXITCODE -ne 0) { throw "tar.exe could not unpack the release (exit $LASTEXITCODE): $(([string]($out | Select-Object -First 1)).Trim())" }
    foreach ($item in @(Get-ChildItem -LiteralPath $Dest -Recurse -Force -ErrorAction SilentlyContinue)) {
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "The release holds a link ($($item.Name)); it was not installed." }
    }
}

function Install-OptiScalerRelease([string]$ExeDir, $Asset = $null) {
    # Downloads the newest OptiScaler release, checks it against GitHub's SHA-256, unpacks it and installs it beside
    # rebar.exe as Install-OptiScaler does. Returns @{ Ok; Message; Tag; Files }. Nothing is kept but what is installed.
    $fail = { param($m) [pscustomobject]@{ Ok = $false; Message = $m; Tag = ""; Files = @() } }
    if ($ExeDir -eq "" -or -not [IO.Directory]::Exists($ExeDir)) { return (& $fail "No rebar.exe is selected, so there is no folder to put OptiScaler in.") }
    $work = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-optiscaler-dl-" + [Guid]::NewGuid().ToString("N"))
    try {
        if ($null -eq $Asset) {
            $Asset = Get-OptiScalerPinnedAsset
        }
        [void][IO.Directory]::CreateDirectory($work)
        $archive = [IO.Path]::Combine($work, [IO.Path]::GetFileName([string]$Asset.Name))
        try {
            $ProgressPreference = "SilentlyContinue"
            Invoke-WebRequest -Uri $Asset.Url -OutFile $archive -Headers @{ "User-Agent" = (Get-RebarUpdateUserAgent) } -UseBasicParsing -TimeoutSec 1800 -ErrorAction Stop
        } catch { return (& $fail "The OptiScaler download failed: $($_.Exception.Message)") }
        $hash = (Get-RebarFileSha256 $archive)
        if (-not $hash.Equals([string]$Asset.Sha256, [StringComparison]::OrdinalIgnoreCase)) { return (& $fail "The download is not the $($Asset.Tag) release GitHub lists (SHA-256 differs). Nothing was installed.") }
        $stage = [IO.Path]::Combine($work, "unpacked")
        try { Expand-OptiScalerArchive $archive $stage } catch { return (& $fail "$($_.Exception.Message)") }
        $r = Install-OptiScaler $stage $ExeDir
        if (-not $r.Ok) { return $r }
        $mfg = Install-OptiScalerMfgPlugin $ExeDir
        $nv = Install-OptiScalerNvidiaFiles $ExeDir
        $mfgText = " $($mfg.Message) $($nv.Message)"
        [pscustomobject]@{ Ok = $true; Message = "OptiScaler $($Asset.Tag) downloaded, checked and installed beside rebar.exe (OptiScaler.dll as dxgi.dll).$mfgText"; Tag = [string]$Asset.Tag; Files = @($r.Files) }
    } catch {
        & $fail "Could not install OptiScaler: $($_.Exception.Message)"
    } finally {
        if ([IO.Directory]::Exists($work)) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Get-OptiScalerNeedsText($Found, [string]$ExeDir) {
    # What OptiScaler's own setup still lacks beside rebar.exe, for the panel's note ("" when nothing).
    # MFG Unlocker's plugin on the XeFG output (it gives 5x and 6x), and the Streamline DLLs in OptiScaler\streamline\.
    if ($null -eq $Found -or [string]$Found.OptiScaler -eq "" -or $null -eq $Found.Ini) { return "" }
    $needs = New-Object System.Collections.Generic.List[string]
    if (([string]$Found.Ini.Output -eq "xefg" -or [string]$Found.Ini.Output -eq "dlssg") -and -not [IO.File]::Exists((Get-OptiScalerMfgPluginPath $ExeDir))) {
        $needs.Add("OptiScaler's MFG Unlocker plugin (OptiScaler\plugins\MFGUnlocker.asi, which gives 5x and 6x) is missing: Configure OptiScaler downloads it.")
    }
    $nvMissing = @(Get-OptiScalerNvidiaMissing $ExeDir)
    if ($nvMissing.Count -gt 0) {
        $needs.Add("NVIDIA files OptiScaler looks for are missing ($($nvMissing -join ', ') in OptiScaler\streamline\ and beside rebar.exe, without nvngx_dlss.dll it detects no DLSS and no DLSS-capable GPU): Configure OptiScaler downloads them.")
    }
    $needs -join " "
}