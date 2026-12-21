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
                "streamline" { "answers for DLSS frame generation (FGInput=$($Found.Ini.Input), FGOutput=$($Found.Ini.Output)): rebar picks its Streamline backend" }
                "own" { "makes frames from its own inputs (FGInput=$($Found.Ini.Input)): rebar's frame generation is not part of it" }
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

function Get-OptiScalerRebarLines([int]$Multiplier) {
    # The OptiScaler.ini lines frame-generation.md gives for rebar (section, key, value): DLSS as its
    # upscaler, frame generation on, taking DLSS-G's inputs (rebar's Streamline backend answers) and
    # making the frames with its DLSS-G output, the multiplier as [DLSSG] InterpolationCount (2x = 1, up
    # to 6x = 5), and the DLSS preset left to rebar, with OptiScaler's own log file on (OptiScaler.log). Above 4x
    # OptiScaler needs DLSS Enabler's provider (FGNvngxReplacement = Arturs); at 4x and below that line is put back to auto.
    if ($Multiplier -lt 2) { $Multiplier = 2 }
    if ($Multiplier -gt 6) { $Multiplier = 6 }
    $lines = @(
        @("Upscalers", "Dx12Upscaler", "dlss"),
        @("FrameGen", "Enabled", "true"),
        @("FrameGen", "FGInput", "dlssg"),
        @("FrameGen", "FGOutput", "dlssg"),
        @("DLSSG", "InterpolationCount", [string]($Multiplier - 1)),
        @("DLSS", "RenderPresetOverride", "auto"),
        @("Log", "LogToFile", "true"),
        @("Log", "LogLevel", "2")
    )
    # 5x and 6x go through DLSS Enabler's Arturs provider; anything lower must not keep that setting from an earlier run.
    $lines += , @("FrameGen", "FGNvngxReplacement", $(if ($Multiplier -gt 4) { "Arturs" } else { "auto" }))
    $lines
}

function Test-OptiScalerLegacyIni([string]$Text) {
    # An ini of OptiScaler 0.9.4 and older (the one DLSS Enabler bundles): it has no FGNvngxReplacement key and its
    # FGOutput takes only nofg, fsrfg, xefg and nukems (no dlssg), so the newer lines would switch frame generation off.
    $Text -match '(?im)^\s*\[FrameGen\]' -and $Text -notmatch '(?im)^\s*;?\s*FGNvngxReplacement\b'
}

function Remove-IniKeyText([string]$Text, [string]$Section, [string]$Key) {
    # $Text without the Key line of Section (and the section itself when that leaves it empty, as when Rebar added it).
    $nl = if ($Text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($l in @(($Text -replace "`r`n", "`n").TrimEnd("`n") -split "`n")) { $lines.Add($l) }
    $head = -1; $hit = -1; $end = $lines.Count
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $t = $lines[$i].Trim()
        if ($t.StartsWith("[")) {
            if ($hit -ge 0) { $end = $i; break }
            $head = if ((($t.Substring(1) -split '\]', 2)[0]).Trim() -ieq $Section) { $i } else { -1 }
            continue
        }
        if ($head -ge 0 -and $hit -lt 0 -and -not $t.StartsWith(";") -and -not $t.StartsWith("#")) {
            $at = $t.IndexOf("=")
            if ($at -ge 1 -and $t.Substring(0, $at).Trim() -ieq $Key) { $hit = $i }
        }
    }
    if ($hit -lt 0) { return $Text }
    $lines.RemoveAt($hit); $end--
    $empty = $true
    for ($j = $head + 1; $j -lt $end; $j++) { if ($lines[$j].Trim() -ne "") { $empty = $false; break } }
    if ($empty) {
        $lines.RemoveRange($head, $end - $head)
        while ($head -gt 0 -and $head -le $lines.Count -and $lines[$head - 1].Trim() -eq "" -and ($head -eq $lines.Count -or $lines[$head].Trim().StartsWith("["))) { $lines.RemoveAt($head - 1); $head-- }
    }
    ($lines -join $nl) + $nl
}
function Get-XefgRouteLines([int]$Multiplier, [string]$Process = "rebar.exe") {
    # The setup that works with Rebar (and Vodka): Rebar's own FSR frame generation (2x) is the INPUT (OptiScaler takes its
    # FSR FG inputs, FGInput=fsrfg) and OptiScaler's XeFG makes the frames (FGOutput=xefg, XeFG InterpolationCount =
    # multiplier - 1: 2x = 1 ... 4x = 3, and 5x/6x = 4/5 with MFG Unlocker loaded as an OptiScaler plugin). 1x is off.
    if ($Multiplier -le 1) { return , @("FrameGen", "Enabled", "false") }
    $m = [Math]::Min([Math]::Max($Multiplier, 2), 6)
    @(
        , @("FrameGen", "Enabled", "true")
        , @("FrameGen", "FGInput", "fsrfg")
        , @("FrameGen", "FGOutput", "xefg")
        , @("XeFG", "InterpolationCount", ($m - 1))
        , @("XeFG", "DynamicMFG", "false")
        , @("Spoofing", "Dxgi", "false")
        , @("Plugins", "LoadAsiPlugins", "true")
        , @("ProcessFilter", "TargetProcessName", $Process)
        , @("Log", "LogToFile", "true")
        , @("Log", "LogLevel", "2")
    )
}

function Get-FrameGenIniLines([int]$Multiplier) {
    # The lines for the multiplier shown in the panels (both OptiScaler and DLSS Enabler): 1x is frame generation off
    # (Enabled=false, the rest of the file stays); 2x to 6x are the XeFG route.
    Get-XefgRouteLines $Multiplier
}

function Get-FrameGenMultiplierFromIni($Ini, [int]$Max = 6) {
    # The multiplier an OptiScaler-format ini (OptiScaler.ini, DLSS Enabler's nvngx.ini) is set to: 1 (off), 2..$Max;
    # 0 when it says nothing about frame generation yet.
    if ($null -eq $Ini) { return 0 }
    if ([string]$Ini.Enabled -eq "false" -or [string]$Ini.Enabled -eq "0") { return 1 }
    if ([string]$Ini.Input -eq "nukems" -or [string]$Ini.Output -eq "nukems") { return 2 }
    if ([string]$Ini.Interpolation -match '^\d+$') { return [Math]::Min([int]$Ini.Interpolation + 1, $Max) }
    0
}

function Get-DlssEnablerState([string]$ExeDir) {
    # DLSS Enabler beside rebar.exe and its nvngx.ini (the same settings as OptiScaler.ini: it carries OptiScaler).
    # Returns @{ Installed; Version; IniPath; Ini; Multiplier (0 unset, 1 off, 2..6); Headless; Text }.
    $r = [ordered]@{ Installed = $false; Version = ""; IniPath = ""; Ini = $null; Multiplier = 0; Headless = $false; Legacy = $false; Text = "" }
    $en = Find-DlssEnabler $ExeDir
    if (-not [bool]$en.Installed) {
        $r.Text = "Not installed beside rebar.exe. DLSS Enabler includes its own OptiScaler and goes up to 6x; install it OR OptiScaler, never both."
        return [pscustomobject]$r
    }
    $r.Installed = $true
    $r.Version = [string]$en.Version
    $r.Headless = [string]$en.Headless -ne ""
    $r.IniPath = [IO.Path]::Combine($ExeDir, "nvngx.ini")
    if ([IO.File]::Exists($r.IniPath)) {
        try { $r.Ini = Read-OptiScalerIniText ([IO.File]::ReadAllText($r.IniPath)) } catch { }
        $orig = if ([IO.File]::Exists("$($r.IniPath).before-rebar")) { "$($r.IniPath).before-rebar" } else { $r.IniPath }
        try { $r.Legacy = [bool](Test-OptiScalerLegacyIni ([IO.File]::ReadAllText($orig))) } catch { }
    }
    $r.Multiplier = Get-FrameGenMultiplierFromIni $r.Ini 6
    $v = if ($r.Version -ne "") { " $($r.Version)" } else { "" }
    $what = if ($r.Multiplier -eq 1) { "frame generation is off in nvngx.ini (1x)" }
        elseif ($r.Multiplier -ge 2) { "nvngx.ini sets frame generation to $($r.Multiplier)x (FGInput=$($r.Ini.Input), FGOutput=$($r.Ini.Output))" }
        elseif ([IO.File]::Exists($r.IniPath)) { "nvngx.ini does not set up frame generation yet: click Configure DLSS Enabler" }
        else { "nvngx.ini was not found beside rebar.exe: click Configure DLSS Enabler to create it" }
    $r.Text = "Installed$v ($ExeDir). $what."
    [pscustomobject]$r
}

function Get-OptiScalerMultiplierNote([int]$Multiplier, [string]$ExeDir = "") {
    # What the chosen multiplier still needs, from OptiScaler.ini's own comments: its DLSS-G output reads
    # Streamline's DLLs from a streamline\ folder (and nvngx_dlssg.dll), and above 4x it also needs DLSS
    # Enabler's dlss-enabler-headless.dll. Looks beside rebar.exe; "" when nothing is missing or unknown.
    if ($ExeDir -eq "" -or -not [IO.Directory]::Exists($ExeDir)) { return "" }
    $missing = New-Object System.Collections.Generic.List[string]
    $sl = [IO.Path]::Combine($ExeDir, "streamline")
    if (-not [IO.File]::Exists([IO.Path]::Combine($sl, "sl.interposer.dll")) -or -not [IO.File]::Exists([IO.Path]::Combine($sl, "nvngx_dlssg.dll"))) { $missing.Add("Streamline's DLLs and nvngx_dlssg.dll in a streamline\ folder (Configure OptiScaler places them once Streamline is downloaded)") }
    if ($Multiplier -gt 4 -and -not [IO.File]::Exists([IO.Path]::Combine($ExeDir, "dlss-enabler-headless.dll"))) { $missing.Add("dlss-enabler-headless.dll from DLSS Enabler (for 5x and 6x; it ships inside DLSS Enabler's installer, so Rebar cannot download it: copy it in yourself)") }
    if ($missing.Count -eq 0) { return "" }
    "OptiScaler's DLSS-G output also needs " + ($missing -join " and ") + " beside rebar.exe; without them OptiScaler falls back to a lower multiplier."
}
function Set-OptiScalerForRebar([string]$IniPath, [int]$Multiplier, [string]$DlssPath = "", [switch]$Enabler) {
    # Writes the guide's lines into OptiScaler.ini (made when missing); the first time, the file as it
    # was is kept beside it as OptiScaler.ini.before-rebar. Returns the new text.
    $text = if ([IO.File]::Exists($IniPath)) { [IO.File]::ReadAllText($IniPath) } else { "" }
    $backup = "$IniPath.before-rebar"
    if ($text -ne "" -and -not [IO.File]::Exists($backup)) { [IO.File]::WriteAllText($backup, $text, (New-Object System.Text.UTF8Encoding $false)) }
    $new = $text
    # DLSS Enabler's nvngx.ini is OptiScaler 0.9.4's: it has no dlssg output, no Arturs and no [DLSSG] section.
    $legacy = Test-OptiScalerLegacyIni $(if ([IO.File]::Exists($backup)) { [IO.File]::ReadAllText($backup) } else { $text })
    if ($legacy) {
        # Keys an earlier Rebar wrote that this version does not know.
        $new = Remove-IniKeyText $new "FrameGen" "FGNvngxReplacement"
        $new = Remove-IniKeyText $new "DLSSG" "InterpolationCount"
    }
    foreach ($l in @(Get-FrameGenIniLines $Multiplier)) { $new = Set-IniKeyText $new $l[0] $l[1] $l[2] }
    # DLSS Enabler's OptiScaler looks for XeSS, FidelityFX and its plugins beside rebar.exe unless told where: the OptiScaler\ folder.
    if ($Enabler -and $Multiplier -ge 2) { $new = Set-IniKeyText $new "Libraries" "OptiDllPath" ([IO.Path]::Combine([IO.Path]::GetDirectoryName($IniPath), "OptiScaler")) }
    # OptiScaler looks for nvngx_dlss.dll beside rebar.exe only; Rebar keeps its copy in %LOCALAPPDATA%\rebar\dlss, so
    # without this line it says "nvngx_dlss.dll not found, DLSS disabled" and falls back to XeSS.
    if ($DlssPath -ne "" -and [IO.File]::Exists($DlssPath)) { $new = Set-IniKeyText $new "Libraries" "NvngxDlssPath" $DlssPath }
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

function Copy-DlssBesideExe([string]$ExeDir, [string]$DlssPath) {
    # OptiScaler and DLSS Enabler look for nvngx_dlss.dll (and nvngx_dlssd.dll, Ray Reconstruction) beside rebar.exe,
    # where Rebar's own downloads are not: copies what Rebar has (from the folder of $DlssPath) in. Returns the names copied.
    $done = New-Object System.Collections.Generic.List[string]
    if ($DlssPath -eq "" -or -not [IO.File]::Exists($DlssPath)) { return $done.ToArray() }
    $src = [IO.Path]::GetDirectoryName($DlssPath)
    foreach ($n in "nvngx_dlss.dll", "nvngx_dlssd.dll") {
        $from = [IO.Path]::Combine($src, $n); $to = [IO.Path]::Combine($ExeDir, $n)
        if ([IO.File]::Exists($from) -and $from -ne $to) { Copy-AddonFile $from $to; $done.Add($n) }
    }
    $done.ToArray()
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
    $clash = Get-OptiScalerEnablerConflict $ExeDir
    if ($clash -ne "") { return (& $fail $clash) }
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

function Install-XefgSupport([string]$ExeDir) {
    # DLSS Enabler carries OptiScaler 0.9.4 but not what XeFG and FSR frame generation load (XeSS' libxess_fg.dll,
    # libxell.dll, FidelityFX's DLLs, the Agility runtime, the plugin folder): copies the OptiScaler\ folder of the pinned
    # OptiScaler release beside rebar.exe, where DLSS Enabler's OptiDllPath is pointed. Returns @{ Ok; Message }.
    if ($ExeDir -eq "" -or -not [IO.Directory]::Exists($ExeDir)) { return [pscustomobject]@{ Ok = $false; Message = "No rebar.exe folder." } }
    $dest = [IO.Path]::Combine($ExeDir, "OptiScaler")
    if ([IO.File]::Exists([IO.Path]::Combine($dest, "libxess_fg.dll")) -and [IO.File]::Exists([IO.Path]::Combine($dest, "amd_fidelityfx_loader_dx12.dll"))) {
        return [pscustomobject]@{ Ok = $true; Message = "OptiScaler\ beside rebar.exe already has XeSS and FidelityFX's libraries." }
    }
    $work = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-xefg-dl-" + [Guid]::NewGuid().ToString("N"))
    try {
        [void][IO.Directory]::CreateDirectory($work)
        $archive = Save-VerifiedAsset (Get-OptiScalerPinnedAsset) $work
        $stage = [IO.Path]::Combine($work, "unpacked")
        Expand-OptiScalerArchive $archive $stage
        $from = [IO.Path]::Combine($stage, "OptiScaler")
        if (-not [IO.Directory]::Exists($from)) { return [pscustomobject]@{ Ok = $false; Message = "The OptiScaler release has no OptiScaler\ folder." } }
        Copy-AddonTree $from $dest
        [pscustomobject]@{ Ok = $true; Message = "XeSS and FidelityFX's libraries copied into OptiScaler\ beside rebar.exe." }
    } catch {
        [pscustomobject]@{ Ok = $false; Message = "Could not fetch OptiScaler's libraries: $($_.Exception.Message)" }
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
    $clash = Get-OptiScalerEnablerConflict $ExeDir
    if ($clash -ne "") { return (& $fail $clash) }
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
        [pscustomobject]@{ Ok = $true; Message = "OptiScaler $($Asset.Tag) downloaded, checked and installed beside rebar.exe (OptiScaler.dll as dxgi.dll)."; Tag = [string]$Asset.Tag; Files = @($r.Files) }
    } catch {
        & $fail "Could not install OptiScaler: $($_.Exception.Message)"
    } finally {
        if ([IO.Directory]::Exists($work)) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Find-DlssRuntimeFile([string[]]$Dirs, [string]$ExeDir = "") {
    # The nvngx_dlss.dll Rebar has: the first of the folders given (and beside rebar.exe) that holds it; "" when none.
    $all = New-Object System.Collections.Generic.List[string]
    if ($ExeDir -ne "") { $all.Add($ExeDir) }
    foreach ($d in $Dirs) { if ($d -ne "") { $all.Add($d) } }
    foreach ($d in $all) {
        $p = [IO.Path]::Combine($d, "nvngx_dlss.dll")
        if ([IO.File]::Exists($p)) { return $p }
    }
    ""
}

function Find-DlssEnabler([string]$ExeDir) {
    # DLSS Enabler beside rebar.exe: usually installed as version.dll next to OptiScaler (recognised by its version
    # resource), with dlss-enabler*.dll files (dlss-enabler-headless.dll is the one OptiScaler's 5x and 6x ask for).
    # DLSS Enabler ships its own build of OptiScaler (dlss-enabler-upscaler.dll), so it and a standalone OptiScaler must never
    # both be installed. Returns @{ Present; Installed; Proxy; Headless; Version; Files }.
    $r = [ordered]@{ Present = $false; Installed = $false; Proxy = ""; Headless = ""; Version = ""; Files = @() }
    if ($ExeDir -eq "" -or -not [IO.Directory]::Exists($ExeDir)) { return [pscustomobject]$r }
    $files = New-Object System.Collections.Generic.List[string]
    foreach ($f in @(Get-ChildItem -LiteralPath $ExeDir -File -Filter "dlss-enabler*.dll" -ErrorAction SilentlyContinue)) {
        $files.Add($f.Name)
        if ($f.Name -ieq "dlss-enabler-headless.dll") { $r.Headless = $f.FullName }
    }
    $proxy = [IO.Path]::Combine($ExeDir, "version.dll")
    if ([IO.File]::Exists($proxy)) {
        try {
            $v = [Diagnostics.FileVersionInfo]::GetVersionInfo($proxy)
            $text = "$($v.ProductName) $($v.FileDescription) $($v.OriginalFilename) $($v.InternalName) $($v.CompanyName)"
            if ($text -match '(?i)dlss[ _-]?enabler') { $r.Proxy = $proxy; $r.Version = ([string]$v.ProductVersion).Trim() }
        } catch { }
    }
    $r.Files = $files.ToArray()
    $r.Present = $r.Proxy -ne "" -or $files.Count -gt 0
    # Installed: DLSS Enabler itself (its version.dll, or its own build of OptiScaler), not just a stray dlss-enabler-headless.dll.
    $r.Installed = $r.Proxy -ne "" -or [IO.File]::Exists([IO.Path]::Combine($ExeDir, "dlss-enabler-upscaler.dll"))
    [pscustomobject]$r
}

function Get-OptiScalerEnablerConflict([string]$ExeDir) {
    # "" or the sentence for DLSS Enabler installed beside rebar.exe: it already includes OptiScaler (0.9.4), so a standalone
    # OptiScaler next to it is a second copy that fights it. One or the other, never both.
    if ($ExeDir -eq "") { return "" }
    $en = Find-DlssEnabler $ExeDir
    if (-not [bool]$en.Installed) { return "" }
    "DLSS Enabler is installed beside rebar.exe and already includes its own OptiScaler (dlss-enabler-upscaler.dll, configured in nvngx.ini). A separate OptiScaler next to it is a second copy and the two fight, so use one or the other: remove DLSS Enabler (its unins000.exe), or keep it and skip this OptiScaler."
}

function Test-OptiScalerStreamlineReady([string]$ExeDir) {
    # streamline\ beside rebar.exe holds what OptiScaler's DLSS-G output loads.
    if ($ExeDir -eq "") { return $false }
    $sl = [IO.Path]::Combine($ExeDir, "streamline")
    [IO.File]::Exists([IO.Path]::Combine($sl, "sl.interposer.dll")) -and [IO.File]::Exists([IO.Path]::Combine($sl, "nvngx_dlssg.dll"))
}

function Get-OptiScalerStreamlineFiles { @("sl.interposer.dll", "sl.common.dll", "sl.dlss.dll", "sl.dlss_g.dll", "sl.reflex.dll", "sl.pcl.dll", "nvngx_dlssg.dll") }

function Sync-OptiScalerStreamline([string]$ExeDir, [string[]]$SourceDirs) {
    # OptiScaler's DLSS-G output reads Streamline's DLLs and nvngx_dlssg.dll from a streamline\ folder beside it
    # (OptiScaler.ini: 'dlssg - requires streamline dlls inside OptiScaler/streamline folder + nvngx_dlssg.dll').
    # rebar.exe reads streamline\ beside itself too, so whatever of those files is missing there is copied in from the
    # Streamline Rebar already downloaded (SHA-256 pinned, NVIDIA-signed), first folder that has it winning.
    # Returns @{ Ok; Message; Missing } (Missing: the file names no source had).
    $result = { param($ok, $m, $miss) [pscustomobject]@{ Ok = $ok; Message = $m; Missing = @($miss) } }
    if ($ExeDir -eq "" -or -not [IO.Directory]::Exists($ExeDir)) { return (& $result $false "No rebar.exe folder." @()) }
    $dest = [IO.Path]::Combine($ExeDir, "streamline")
    $destFull = [IO.Path]::GetFullPath($dest).TrimEnd("\")
    $dirs = @($SourceDirs | Where-Object { [string]$_ -ne "" -and [IO.Directory]::Exists([string]$_) -and -not [IO.Path]::GetFullPath([string]$_).TrimEnd("\").Equals($destFull, [StringComparison]::OrdinalIgnoreCase) })
    $missing = New-Object System.Collections.Generic.List[string]
    $copied = 0
    try {
        foreach ($f in @(Get-OptiScalerStreamlineFiles)) {
            $to = [IO.Path]::Combine($dest, $f)
            if ([IO.File]::Exists($to)) { continue }
            $from = ""
            foreach ($d in $dirs) { $c = [IO.Path]::Combine([string]$d, $f); if ([IO.File]::Exists($c)) { $from = $c; break } }
            if ($from -eq "") { $missing.Add($f); continue }
            [void][IO.Directory]::CreateDirectory($dest)
            [IO.File]::Copy($from, $to, $true); $copied++
        }
    } catch { return (& $result $false "Could not copy Streamline into ${dest}: $($_.Exception.Message)" @()) }
    if ($missing.Count -gt 0) { return (& $result $false "OptiScaler's DLSS-G output still needs these in streamline\ beside rebar.exe: $($missing -join ', '). Download Streamline (and the DLSS runtimes) first." $missing) }
    $msg = if ($copied -gt 0) { "Streamline copied into streamline\ beside rebar.exe ($copied files), where OptiScaler looks." } else { "streamline\ beside rebar.exe already has what OptiScaler needs." }
    & $result $true $msg @()
}
function Test-OptiScalerNeedsStreamline($Found) {
    # OptiScaler beside rebar.exe, set up with its DLSS-G output (FGOutput=dlssg).
    $null -ne $Found -and [string]$Found.OptiScaler -ne "" -and [string]$Found.Route -ne "off" -and $null -ne $Found.Ini -and [string]$Found.Ini.Output -eq "dlssg"
}

function Get-OptiScalerNeedsText($Found, [string]$ExeDir) {
    # What OptiScaler's own setup still lacks beside rebar.exe, for the panel's note ("" when nothing).
    # Streamline's folder when its DLSS-G output is on; DLSS Enabler's DLL for 5x and 6x.
    if ($null -eq $Found -or [string]$Found.OptiScaler -eq "" -or $null -eq $Found.Ini) { return "" }
    if ([string]$Found.Ini.Output -eq "xefg" -and [string]$Found.Ini.Interpolation -match '^\d+$' -and [int]$Found.Ini.Interpolation -gt 3) {
        if (-not [IO.File]::Exists([IO.Path]::Combine($ExeDir, "OptiScaler\plugins\MFGUnlocker.asi"))) { return "XeFG goes past 4x only with MFG Unlocker loaded as OptiScaler\plugins\MFGUnlocker.asi: Configure copies it once it is downloaded." }
        return ""
    }
    if ([string]$Found.Ini.Output -ne "dlssg") { return "" }
    $mult = 2
    if ([string]$Found.Ini.Interpolation -match '^\d+$') { $mult = [int]$Found.Ini.Interpolation + 1 }
    Get-OptiScalerMultiplierNote $mult $ExeDir
}