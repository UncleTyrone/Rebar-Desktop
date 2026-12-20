# lib/DisplayHdr.ps1: Live DisplayConfig/Win32 HDR probe, multi-monitor picker & post-launch
# window placement (SetWindowPos), and live Render Input WxH -> Output WxH upscaler preview.
# Pure PowerShell 5.1 + inline C# P/Invoke, ASCII only.

function Initialize-DisplayNative {
    if ($null -ne ([System.Management.Automation.PSTypeName]"Rebar.DisplayNative").Type) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace Rebar {
public static class DisplayNative {
[StructLayout(LayoutKind.Sequential)]
public struct LUID { public uint LowPart; public int HighPart; }

[StructLayout(LayoutKind.Sequential)]
public struct DISPLAYCONFIG_PATH_SOURCE_INFO {
    public LUID adapterId;
    public uint id;
    public uint modeInfoIdx;
    public uint statusFlags;
}

[StructLayout(LayoutKind.Sequential)]
public struct DISPLAYCONFIG_RATIONAL { public uint Numerator; public uint Denominator; }

[StructLayout(LayoutKind.Sequential)]
public struct DISPLAYCONFIG_PATH_TARGET_INFO {
    public LUID adapterId;
    public uint id;
    public uint modeInfoIdx;
    public uint outputTechnology;
    public uint rotation;
    public uint scaling;
    public DISPLAYCONFIG_RATIONAL refreshRate;
    public uint scanLineOrdering;
    public int targetAvailable;
    public uint statusFlags;
}

[StructLayout(LayoutKind.Sequential)]
public struct DISPLAYCONFIG_PATH_INFO {
    public DISPLAYCONFIG_PATH_SOURCE_INFO sourceInfo;
    public DISPLAYCONFIG_PATH_TARGET_INFO targetInfo;
    public uint flags;
}

[StructLayout(LayoutKind.Sequential)]
public struct DISPLAYCONFIG_MODE_INFO {
    public uint infoType;
    public uint id;
    public LUID adapterId;
    [MarshalAs(UnmanagedType.ByValArray, SizeConst = 48)]
    public byte[] data;
}

[StructLayout(LayoutKind.Sequential)]
public struct DISPLAYCONFIG_DEVICE_INFO_HEADER {
    public int type;
    public uint size;
    public LUID adapterId;
    public uint id;
}

[StructLayout(LayoutKind.Sequential)]
public struct DISPLAYCONFIG_GET_ADVANCED_COLOR_INFO {
    public DISPLAYCONFIG_DEVICE_INFO_HEADER header;
    public uint value;
    public int colorEncoding;
    public uint bitsPerColorChannel;
}

[StructLayout(LayoutKind.Sequential)]
public struct DISPLAYCONFIG_SDR_WHITE_LEVEL {
    public DISPLAYCONFIG_DEVICE_INFO_HEADER header;
    public uint SDRWhiteLevel;
}

[DllImport("user32.dll")]
public static extern int GetDisplayConfigBufferSizes(uint flags, out uint numPathArrayElements, out uint numModeInfoArrayElements);

[DllImport("user32.dll")]
public static extern int QueryDisplayConfig(uint flags, ref uint numPathArrayElements, [Out] DISPLAYCONFIG_PATH_INFO[] pathArray, ref uint numModeInfoArrayElements, [Out] DISPLAYCONFIG_MODE_INFO[] modeInfoArray, IntPtr currentTopologyId);

[DllImport("user32.dll")]
public static extern int DisplayConfigGetDeviceInfo(ref DISPLAYCONFIG_GET_ADVANCED_COLOR_INFO requestPacket);

[DllImport("user32.dll")]
public static extern int DisplayConfigGetDeviceInfo(ref DISPLAYCONFIG_SDR_WHITE_LEVEL requestPacket);

[DllImport("user32.dll", SetLastError = true)]
public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);

public static string QueryHdrSummary() {
    uint pCount = 0, mCount = 0;
    if (GetDisplayConfigBufferSizes(2, out pCount, out mCount) != 0 || pCount == 0) return "";
    var paths = new DISPLAYCONFIG_PATH_INFO[pCount];
    var modes = new DISPLAYCONFIG_MODE_INFO[mCount];
    if (QueryDisplayConfig(2, ref pCount, paths, ref mCount, modes, IntPtr.Zero) != 0) return "";
    var sb = new System.Text.StringBuilder();
    for (int i = 0; i < pCount; i++) {
        var ac = new DISPLAYCONFIG_GET_ADVANCED_COLOR_INFO();
        ac.header.type = 9;
        ac.header.size = (uint)Marshal.SizeOf(typeof(DISPLAYCONFIG_GET_ADVANCED_COLOR_INFO));
        ac.header.adapterId = paths[i].targetInfo.adapterId;
        ac.header.id = paths[i].targetInfo.id;
        bool supp = false, en = false;
        uint bpc = 8;
        if (DisplayConfigGetDeviceInfo(ref ac) == 0) {
            supp = (ac.value & 1u) != 0;
            en = (ac.value & 2u) != 0;
            bpc = ac.bitsPerColorChannel;
        }
        uint sdrNits = 80;
        var wl = new DISPLAYCONFIG_SDR_WHITE_LEVEL();
        wl.header.type = 11;
        wl.header.size = (uint)Marshal.SizeOf(typeof(DISPLAYCONFIG_SDR_WHITE_LEVEL));
        wl.header.adapterId = paths[i].targetInfo.adapterId;
        wl.header.id = paths[i].targetInfo.id;
        if (DisplayConfigGetDeviceInfo(ref wl) == 0 && wl.SDRWhiteLevel > 0) {
            sdrNits = (uint)Math.Round(wl.SDRWhiteLevel * 80.0 / 1000.0);
        }
        sb.Append(i).Append('|').Append(supp ? 1 : 0).Append('|').Append(en ? 1 : 0).Append('|').Append(bpc).Append('|').Append(sdrNits).Append('\n');
    }
    return sb.ToString();
}
}
}
'@ -ErrorAction SilentlyContinue
}

function Get-PrimaryDisplaySize {
    # Native pixel size of the Windows primary display, as WxH, or empty when it cannot be read.
    try {
        $mon = @(Get-DisplayMonitors | Where-Object { [bool]$_.Primary } | Select-Object -First 1)
        if ($mon.Count -eq 0) { $mon = @(Get-DisplayMonitors | Select-Object -First 1) }
        if ($mon.Count -eq 0) { return "" }
        $w = [int]$mon[0].Width; $h = [int]$mon[0].Height
        if ($w -ge 640 -and $w -le 7680 -and $h -ge 360 -and $h -le 4320) { return "${w}x${h}" }
    } catch { }
    ""
}

function Get-DisplayMonitors {
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue
    Initialize-DisplayNative
    $hdrRows = @{}
    try {
        if ($null -ne ([System.Management.Automation.PSTypeName]"Rebar.DisplayNative").Type) {
            $raw = [Rebar.DisplayNative]::QueryHdrSummary()
            foreach ($line in @($raw -split "`n")) {
                $parts = $line.Trim() -split '\|'
                if ($parts.Count -ge 5) {
                    $hdrRows[[int]$parts[0]] = @{ Supported = ($parts[1] -eq "1"); Enabled = ($parts[2] -eq "1"); Bpc = [int]$parts[3]; SdrNits = [int]$parts[4] }
                }
            }
        }
    } catch { }

    $screens = @([System.Windows.Forms.Screen]::AllScreens)
    $list = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt $screens.Count; $i++) {
        $sc = $screens[$i]
        $hdr = if ($hdrRows.ContainsKey($i)) { $hdrRows[$i] } else { @{ Supported = $false; Enabled = $false; Bpc = 8; SdrNits = 80 } }
        $hdrTag = if ($hdr.Enabled) { "HDR ON ($($hdr.Bpc)-bit, SDR $($hdr.SdrNits) nits)" } elseif ($hdr.Supported) { "HDR capable (off)" } else { "SDR ($($hdr.Bpc)-bit)" }
        $pri = if ($sc.Primary) { "Primary" } else { "Display $($i + 1)" }
        $id = [string]$sc.DeviceName
        $list.Add([pscustomobject]@{
            Index         = $i
            Id            = $id
            Name          = $pri
            Primary       = [bool]$sc.Primary
            Width         = [int]$sc.Bounds.Width
            Height        = [int]$sc.Bounds.Height
            Left          = [int]$sc.Bounds.Left
            Top           = [int]$sc.Bounds.Top
            HdrSupported  = [bool]$hdr.Supported
            HdrEnabled    = [bool]$hdr.Enabled
            BitsPerColor  = [int]$hdr.Bpc
            SdrWhiteNits  = [int]$hdr.SdrNits
            DisplayLabel  = "$pri ($($sc.Bounds.Width)x$($sc.Bounds.Height)) - $hdrTag"
        })
    }
    # Always place Windows' Primary display first so it is the default active display.
    @($list | Sort-Object -Property @{ Expression = { if ($_.Primary) { 0 } else { 1 } } }, Index)
}

function Move-WindowHandleToMonitor([IntPtr]$Hwnd, $Monitor) {
    if ($Hwnd -eq [IntPtr]::Zero -or $null -eq $Monitor) { return $false }
    Initialize-DisplayNative
    try {
        # SWP_NOSIZE (0x0001) | SWP_NOZORDER (0x0004) | SWP_NOACTIVATE (0x0010)
        return [Rebar.DisplayNative]::SetWindowPos($Hwnd, [IntPtr]::Zero, [int]$Monitor.Left, [int]$Monitor.Top, 0, 0, 0x0015)
    } catch { return $false }
}

function Get-UpscalerScaleFactor([string]$Quality = "quality", [string]$ExplicitScale = "") {
    $ex = 0.0
    if ($ExplicitScale -ne "" -and [double]::TryParse($ExplicitScale, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$ex)) {
        if ($ex -gt 1.5 -and $ex -le 100.0) { return ($ex / 100.0) }
        if ($ex -ge 0.25 -and $ex -le 1.0) { return $ex }
    }
    switch (([string]$Quality).Trim().ToLowerInvariant()) {
        "native"            { 1.0 }
        "dlaa"              { 1.0 }
        "ultra_quality"     { 0.77 }
        "ultra-quality"     { 0.77 }
        "quality"           { 0.6667 }
        "balanced"          { 0.58 }
        "performance"       { 0.50 }
        "ultra_performance" { 0.3333 }
        "ultra-performance" { 0.3333 }
        default             { 1.0 }
    }
}

function Get-UpscalerResolutionPreview([int]$OutputWidth, [int]$OutputHeight, [string]$Upscaler = "off", [string]$Quality = "quality", [string]$ExplicitScale = "") {
    if ($OutputWidth -le 0) { $OutputWidth = 1920 }
    if ($OutputHeight -le 0) { $OutputHeight = 1080 }
    $up = ([string]$Upscaler).Trim().ToLowerInvariant()
    $factor = if ($up -eq "" -or $up -eq "off" -or $up -eq "none") { 1.0 } else { Get-UpscalerScaleFactor $Quality $ExplicitScale }
    $inW = [int]([Math]::Round(($OutputWidth * $factor) / 2.0) * 2)
    $inH = [int]([Math]::Round(($OutputHeight * $factor) / 2.0) * 2)
    if ($inW -lt 320) { $inW = 320 }
    if ($inH -lt 180) { $inH = 180 }
    $pct = [int][Math]::Round($factor * 100.0)
    $label = if ($factor -ge 0.999) {
        "Native ${OutputWidth}x${OutputHeight} (100%)"
    } else {
        "Render ${inW}x${inH} ($pct%) -> Output ${OutputWidth}x${OutputHeight} ($($up.ToUpperInvariant()) $Quality)"
    }
    [pscustomobject]@{
        InputWidth   = $inW
        InputHeight  = $inH
        OutputWidth  = $OutputWidth
        OutputHeight = $OutputHeight
        ScalePercent = $pct
        Label        = $label
    }
}

function Update-DisplayHdrUi($App, [switch]$Cached) {
    # Opening a page never reads the displays again: -Cached reuses the list read earlier in the session
    # (at start-up or the first time), and only the Refresh button reads it afresh. A PC that cannot be
    # read (no HDR, a remote session, the native call failing) gets a plain list and one quiet attempt,
    # never an error dialog and never a new attempt on every page open.
    try { Update-DisplayHdrUiCore $App -Cached:$Cached }
    catch {
        try {
            $App["Monitors"] = @()
            $App["MonitorsAt"] = [datetime]::UtcNow
            if ($App.El.ContainsKey("DisplayHdrStatus")) { $App.El.DisplayHdrStatus.Text = "Display details are not available on this PC." }
        } catch { }
    }
}

function Update-DisplayHdrUiCore($App, [switch]$Cached) {
    $e = $App.El
    $monitors = $null
    if ($Cached -and $App.ContainsKey("MonitorsAt") -and $null -ne $App["Monitors"]) { $monitors = @($App["Monitors"]) }
    if ($null -eq $monitors) {
        $monitors = @()
        try { $monitors = @(Get-DisplayMonitors) } catch { $monitors = @() }
        $App["Monitors"] = $monitors
        $App["MonitorsAt"] = [datetime]::UtcNow
    }
    if ($e.ContainsKey("DisplayMonitorPicker")) {
        $wasLoading = $App.Loading
        $App.Loading = $true
        try {
            $e.DisplayMonitorPicker.ItemsSource = $null
            $e.DisplayMonitorPicker.Items.Clear()
            $e.DisplayMonitorPicker.DisplayMemberPath = ""
            $e.DisplayMonitorPicker.SelectedValuePath = ""
            $pref = [string]$App.Settings.PreferredMonitorId
            $pick = $null
            $primaryPick = $null
            foreach ($mon in $monitors) {
                $cbi = New-Object System.Windows.Controls.ComboBoxItem
                $cbi.Content = [string]$mon.DisplayLabel
                $cbi.Tag = $mon
                [void]$e.DisplayMonitorPicker.Items.Add($cbi)
                if ([bool]$mon.Primary -and $null -eq $primaryPick) { $primaryPick = $cbi }
                if ($pref -ne "" -and [string]$mon.Id -eq $pref) { $pick = $cbi }
            }
            if ($null -ne $pick) { $e.DisplayMonitorPicker.SelectedItem = $pick }
            elseif ($null -ne $primaryPick) { $e.DisplayMonitorPicker.SelectedItem = $primaryPick }
            elseif ($e.DisplayMonitorPicker.Items.Count -gt 0) { $e.DisplayMonitorPicker.SelectedIndex = 0 }
            else {
                $cbi = New-Object System.Windows.Controls.ComboBoxItem
                $cbi.Content = "Default display"
                $cbi.Tag = $null
                [void]$e.DisplayMonitorPicker.Items.Add($cbi)
                $e.DisplayMonitorPicker.SelectedIndex = 0
            }
        } finally { $App.Loading = $wasLoading }
    }
    if ($e.ContainsKey("DisplayHdrStatus")) {
        $selItem = if ($e.ContainsKey("DisplayMonitorPicker")) { $e.DisplayMonitorPicker.SelectedItem } else { $null }
        $primaryMon = @($monitors | Where-Object { [bool]$_.Primary }) | Select-Object -First 1
        $sel = if ($null -ne $selItem -and $null -ne $selItem.Tag) { $selItem.Tag } elseif ($null -ne $primaryMon) { $primaryMon } elseif ($monitors.Count -gt 0) { $monitors[0] } else { $null }
        if ($null -ne $sel) {
            $e.DisplayHdrStatus.Text = "Active display: $($sel.DisplayLabel)"
        }
    }
    Update-UpscalerResolutionPreviewUi $App
}

function Invoke-UiDisplayRefresh($App, $Control, $Info) {
    # The Refresh button is the one place the displays are read again.
    Update-DisplayHdrUi $App
}

function Update-UpscalerResolutionPreviewUi($App) {
    $e = $App.El
    if (-not $e.ContainsKey("UpscalerResPreview")) { return }
    $tab = Get-GridTable $App.Settings
    $outW = 1920; $outH = 1080
    # @(...) around the whole if: a one-monitor list would otherwise come out as the bare object, with no Count.
    $monitors = @(if ($App.ContainsKey("Monitors") -and $null -ne $App["Monitors"]) { @($App["Monitors"]) })
    if ($monitors.Count -gt 0) {
        $pri = @($monitors | Where-Object { $_.Primary }) | Select-Object -First 1
        if ($null -eq $pri) { $pri = $monitors[0] }
        $outW = [int]$pri.Width; $outH = [int]$pri.Height
    }
    if ($tab.Contains("REBAR_RESOLUTION") -and ([string]$tab["REBAR_RESOLUTION"]) -match '^(\d+)x(\d+)$') {
        $outW = [int]$Matches[1]; $outH = [int]$Matches[2]
    }
    $up = if ($tab.Contains("REBAR_UPSCALER")) { [string]$tab["REBAR_UPSCALER"] } else { "off" }
    $q = if ($tab.Contains("REBAR_UPSCALER_QUALITY")) { [string]$tab["REBAR_UPSCALER_QUALITY"] } else { "quality" }
    $sc = if ($tab.Contains("REBAR_RENDER_SCALE")) { [string]$tab["REBAR_RENDER_SCALE"] } else { "" }
    $prev = Get-UpscalerResolutionPreview $outW $outH $up $q $sc
    $e.UpscalerResPreview.Text = $prev.Label
}

function Invoke-UiMonitorPicked($App, $Control, $Info) {
    if ($App.Loading) { return }
    $sel = $App.El.DisplayMonitorPicker.SelectedItem
    $mon = if ($null -ne $sel) { $sel.Tag } else { $null }
    $id = if ($null -ne $mon) { [string]$mon.Id } else { "" }
    $App.Settings.PreferredMonitorId = $id
    Save-AppSettings $App
    Update-DisplayHdrUi $App -Cached
}
