# lib/Theme.ps1: Expanded Vice-Sunset Dark / Clean Light / System theme engine + native DWM
# title bar dark mode + UI scaling (50%-100%) + New-tag tracking. Pure functions, ASCII only.

function Get-RebarThemeModes {
    @(
        [pscustomobject]@{ Id = "dark";   Label = "Vice Sunset (Dark)" }
        [pscustomobject]@{ Id = "light";  Label = "Clean Day (Light)" }
        [pscustomobject]@{ Id = "system"; Label = "Follow Windows" }
    )
}

function Get-SystemUsesLightTheme {
    try {
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("Software\Microsoft\Windows\CurrentVersion\Themes\Personalize")
        if ($null -eq $key) { return $false }
        try {
            $val = $key.GetValue("AppsUseLightTheme", 0)
            return ([int]$val -ne 0)
        } finally { $key.Dispose() }
    } catch { return $false }
}

function Resolve-RebarTheme([string]$Mode) {
    $m = ([string]$Mode).Trim().ToLowerInvariant()
    if ($m -eq "light") { return "light" }
    if ($m -eq "system") {
        if (Get-SystemUsesLightTheme) { return "light" }
        return "dark"
    }
    "dark"
}

function Get-RebarThemeTokens([string]$Resolved) {
    if ($Resolved -eq "light") {
        return [ordered]@{
            Night         = "#F4F1FA"
            Field         = "#FFFFFF"
            Surface       = "#FFFFFF"
            Surface2      = "#EFEAF8"
            Surface3      = "#E4DCF2"
            Line          = "#D0C4E4"
            LineHot       = "#A78FD0"
            Text          = "#1C142B"
            Muted         = "#4D4066"
            Dim           = "#6E6188"
            Pink          = "#D9237B"
            Orange        = "#C96A09"
            Gold          = "#B86200"
            Teal          = "#007B94"
            Sky           = "#007B94"
            Ok            = "#0C7B4B"
            Bad           = "#C62848"
            OkSoft        = "#220C7B4B"
            BadSoft       = "#22C62848"
            GoldSoft      = "#22B86200"
            TealSoft      = "#1F007B94"
            PinkSoft      = "#1FD9237B"
            OnSunset      = "#FFFFFF"
            SaveIdleBg    = "#EFEAF8"
            SaveIdleHover = "#E4DCF2"
            SaveIdleBorder = "#BBAAD8"
            SaveIdleFg    = "#1C142B"
            SaveOkBg      = "#0C7B4B"
            SaveOkBorder  = "#0A643D"
            SaveOkFg      = "#FFFFFF"
            SaveErrBg     = "#C62848"
            SaveErrBorder = "#A31E39"
            SaveErrFg     = "#FFFFFF"
        }
    }
    [ordered]@{
        Night         = "#110D1C"
        Field         = "#0F0B18"
        Surface       = "#181228"
        Surface2      = "#231A38"
        Surface3      = "#2C2145"
        Line          = "#3A2B52"
        LineHot       = "#5A4578"
        Text          = "#E8E2F4"
        Muted         = "#C6BEDA"
        Dim           = "#9288AC"
        Pink          = "#FF4FA3"
        Orange        = "#FFB85C"
        Gold          = "#FFB85C"
        Teal          = "#5CEBFF"
        Sky           = "#5CEBFF"
        Ok            = "#5CFFB8"
        Bad           = "#FF6E8C"
        OkSoft        = "#1F5CFFB8"
        BadSoft       = "#24FF6E8C"
        GoldSoft      = "#22FFB85C"
        TealSoft      = "#1F5CEBFF"
        PinkSoft      = "#22FF4FA3"
        OnSunset      = "#110D1C"
        SaveIdleBg    = "#2A2438"
        SaveIdleHover = "#352E46"
        SaveIdleBorder = "#4A4060"
        SaveIdleFg    = "#E8E2F4"
        SaveOkBg      = "#1A5A42"
        SaveOkBorder  = "#5CFFB8"
        SaveOkFg      = "#FFFFFF"
        SaveErrBg     = "#6A2438"
        SaveErrBorder = "#FF6E8C"
        SaveErrFg     = "#FFFFFF"
    }
}

function Set-WindowImmersiveDarkMode($Window, [bool]$Dark) {
    if ($null -eq $Window) { return }
    try {
        if ($null -eq ([System.Management.Automation.PSTypeName]"Rebar.DwmNative").Type) {
            Add-Type -Namespace "Rebar" -Name "DwmNative" -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("dwmapi.dll", PreserveSig = true)]
public static extern int DwmSetWindowAttribute(System.IntPtr hwnd, int attr, ref int attrValue, int attrSize);
'@ -ErrorAction Stop
        }
        $helper = New-Object System.Windows.Interop.WindowInteropHelper($Window)
        if ($helper.Handle -ne [IntPtr]::Zero) {
            $val = if ($Dark) { 1 } else { 0 }
            [void][Rebar.DwmNative]::DwmSetWindowAttribute($helper.Handle, 20, [ref]$val, 4)
        }
    } catch { }
}

function Apply-RebarTheme($Root, $Window, [string]$Mode = "dark") {
    $resolved = Resolve-RebarTheme $Mode
    $tokens = Get-RebarThemeTokens $resolved
    $targets = New-Object System.Collections.Generic.List[object]
    if ($null -ne $Root -and $null -ne $Root.Resources) { $targets.Add($Root.Resources) }
    if ($null -ne $Window -and $null -ne $Window.Resources) { $targets.Add($Window.Resources) }
    $conv = New-Object System.Windows.Media.ColorConverter
    foreach ($dict in $targets) {
        foreach ($k in @($tokens.Keys)) {
            $col = [System.Windows.Media.Color]$conv.ConvertFromString([string]$tokens[$k])
            $brush = New-Object System.Windows.Media.SolidColorBrush($col)
            $brush.Freeze()
            $dict[$k] = $brush
            $colorKey = "${k}Color"
            if ($dict.Contains($colorKey)) { $dict[$colorKey] = $col }
        }
        # Also update RailWash / TitleWash soft backdrops cleanly for light vs dark
        $rail = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]$conv.ConvertFromString($(if ($resolved -eq "light") { "#EBE4F7" } else { "#140F22" })))
        $rail.Freeze()
        $dict["RailWash"] = $rail
    }
    if ($null -ne $Window) {
        $Window.Background = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]$conv.ConvertFromString([string]$tokens["Night"]))
        $Window.Foreground = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]$conv.ConvertFromString([string]$tokens["Text"]))
        Set-WindowImmersiveDarkMode $Window ($resolved -eq "dark")
    }
    $resolved
}

function Apply-RebarUiScale($Root, [int]$ScalePercent = 100) {
    if ($null -eq $Root) { return 100 }
    $clamped = [Math]::Max(50, [Math]::Min(100, $ScalePercent))
    $factor = [double]$clamped / 100.0
    if ($clamped -eq 100) {
        $Root.LayoutTransform = [System.Windows.Media.Transform]::Identity
    } else {
        $Root.LayoutTransform = New-Object System.Windows.Media.ScaleTransform($factor, $factor)
    }
    $clamped
}

function Test-NewTagSeen([string]$SeenCsv, [string]$Tag) {
    $t = ([string]$Tag).Trim().ToLowerInvariant()
    if ($t -eq "") { return $true }
    $parts = @(([string]$SeenCsv) -split '[|,]' | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ -ne "" })
    $parts -contains $t
}

function Add-SeenNewTag([string]$SeenCsv, [string]$Tag) {
    $t = ([string]$Tag).Trim().ToLowerInvariant()
    if ($t -eq "") { return [string]$SeenCsv }
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($p in @(([string]$SeenCsv) -split '[|,]')) {
        $c = $p.Trim().ToLowerInvariant()
        if ($c -ne "" -and -not $parts.Contains($c)) { $parts.Add($c) }
    }
    if (-not $parts.Contains($t)) { $parts.Add($t) }
    ($parts.ToArray() -join "|")
}
