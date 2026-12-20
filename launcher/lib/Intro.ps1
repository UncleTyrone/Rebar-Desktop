# lib/Intro.ps1: line-for-line port of Veyra-NRVideo qml/Veyra/DuskIntro.qml (+ StartupMusic).
# Assets: ui/intro/* (GPL-3.0 scene plates from Veyra; Rebar wordmark layers). Music:
# ui/intro/media/startup-music.mp3 (Veyra runtime package; not GPL source).

function Test-ShouldShowIntro($App) {
    if ($null -eq $App -or $App.Headless -or -not $App.Animate) { return $false }
    if ($null -eq $App.El -or -not $App.El.ContainsKey("IntroHost")) { return $false }
    $s = $App.Settings
    if ($null -ne $s -and $s.Contains("ShowIntro") -and -not [bool]$s.ShowIntro) { return $false }
    $true
}

function Test-ShouldPlayIntroMusic($App) {
    if ($null -eq $App -or $App.Headless) { return $false }
    $s = $App.Settings
    if ($null -ne $s -and $s.Contains("ShowIntroMusic") -and -not [bool]$s.ShowIntroMusic) { return $false }
    $true
}

function Get-IntroDir($App) { [IO.Path]::Combine($App.AppRoot, "ui", "intro") }

function Get-IntroMusicPath($App) {
    $p = [IO.Path]::Combine((Get-IntroDir $App), "media", "startup-music.mp3")
    if ([IO.File]::Exists($p)) { return $p }
    $alt = [IO.Path]::Combine($App.AppRoot, "media", "startup-music.mp3")
    if ([IO.File]::Exists($alt)) { return $alt }
    ""
}

function Set-IntroBitmap($Image, [string]$Path) {
    if ($null -eq $Image -or -not [IO.File]::Exists($Path)) { return $null }
    $bmp = New-Object System.Windows.Media.Imaging.BitmapImage
    $bmp.BeginInit()
    $bmp.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
    $bmp.UriSource = [Uri]::new($Path)
    $bmp.EndInit()
    $bmp.Freeze()
    $Image.Source = $bmp
    $bmp
}

function New-IntroImage([string]$Path, [double]$W = 0, [double]$H = 0) {
    $img = New-Object System.Windows.Controls.Image
    $img.Stretch = "Fill"
    $img.SnapsToDevicePixels = $true
    if ($W -gt 0) { $img.Width = $W }
    if ($H -gt 0) { $img.Height = $H }
    [void](Set-IntroBitmap $img $Path)
    $img
}

function Get-IntroColor([string]$Hex) {
    [System.Windows.Media.Color][System.Windows.Media.ColorConverter]::ConvertFromString($Hex)
}

function Mix-IntroColor([string]$FromHex, [string]$ToHex, [double]$Blend) {
    # Never assign Color into a [string] parameter (PS params are case-insensitive).
    $fromCol = Get-IntroColor $FromHex
    $toCol = Get-IntroColor $ToHex
    $u = Get-IntroClamp01 $Blend
    [System.Windows.Media.Color]::FromRgb(
        [byte]([math]::Round($fromCol.R + ($toCol.R - $fromCol.R) * $u)),
        [byte]([math]::Round($fromCol.G + ($toCol.G - $fromCol.G) * $u)),
        [byte]([math]::Round($fromCol.B + ($toCol.B - $fromCol.B) * $u))
    )
}

function Get-IntroClamp01([double]$x) {
    if ($x -le 0) { return 0.0 }
    if ($x -ge 1) { return 1.0 }
    return $x
}
function Get-IntroSpan([double]$ms, [double]$a, [double]$b) {
    if ($b -le $a) { return 1.0 }
    return (Get-IntroClamp01 (($ms - $a) / ($b - $a)))
}
function Get-IntroMix([double]$a, [double]$b, [double]$t) { return ($a + ($b - $a) * $t) }
function Get-IntroOutCubic([double]$t) {
    $t = Get-IntroClamp01 $t
    return (1 - [math]::Pow(1 - $t, 3))
}
function Get-IntroOutExpo([double]$t) {
    $t = Get-IntroClamp01 $t
    if ($t -ge 1) { return 1 }
    return (1 - [math]::Pow(2, -10 * $t))
}
function Get-IntroInOutCubic([double]$t) {
    $t = Get-IntroClamp01 $t
    if ($t -lt 0.5) { return (4 * $t * $t * $t) }
    return (1 - [math]::Pow(-2 * $t + 2, 3) / 2)
}
function Get-IntroInOutQuart([double]$t) {
    $t = Get-IntroClamp01 $t
    if ($t -lt 0.5) { return (8 * $t * $t * $t * $t) }
    return (1 - [math]::Pow(-2 * $t + 2, 4) / 2)
}
function Get-IntroInOutSine([double]$t) {
    $t = Get-IntroClamp01 $t
    return ((1 - [math]::Cos([math]::PI * $t)) / 2)
}
function Get-IntroRnd([int]$i, [int]$k) {
    $x = [math]::Sin($i * 127.1 + $k * 311.7) * 43758.5453
    $x - [math]::Floor($x)
}

function Get-IntroLanding([double]$t, [double]$appear, [double]$land, [double]$rush, [double]$k0, [double]$thud) {
    if ($t -ge $land) {
        $u = $t - $land
        return -$thud * [math]::Exp(-$u / 110) * [math]::Sin(2 * [math]::PI * $u / 240)
    }
    $k1 = $k0 * 0.8
    $r0 = $land - $rush
    if ($t -lt $r0) { return (Get-IntroMix $k0 $k1 (Get-IntroSpan $t $appear $r0)) }
    $v = Get-IntroSpan $t $r0 $land
    return ($k1 * (1 - $v * $v * $v))
}

function Get-IntroKick([double]$t, [double]$beat, [double]$amount) {
    if ($t -lt $beat) { return 0.0 }
    $u = $t - $beat
    return ($amount * [math]::Exp(-$u / 150.0) * [math]::Cos(2 * [math]::PI * $u / 320.0))
}

function Get-IntroShake([double]$t, [double]$beat, [double]$px, [double]$period, [double]$phase) {
    if ($t -lt $beat) { return 0.0 }
    $u = $t - $beat
    return ($px * [math]::Exp(-$u / 90.0) * [math]::Sin(2 * [math]::PI * $u / $period + $phase))
}

function Initialize-BrandMark($App) {
    # Header logo uses the same wordmark plates as the intro (seamless handoff).
    if ($null -eq $App -or $null -eq $App.El) { return }
    $dir = Get-IntroDir $App
    if ($App.El.ContainsKey("BrandMark")) {
        [void](Set-IntroBitmap $App.El.BrandMark ([IO.Path]::Combine($dir, "wordmark-rebar.png")))
    }
    if ($App.El.ContainsKey("BrandGlow")) {
        [void](Set-IntroBitmap $App.El.BrandGlow ([IO.Path]::Combine($dir, "wordmark-rebar-glow.png")))
    }
}

function Set-BrandMarkVisible($App, [bool]$On) {
    if ($null -eq $App -or $null -eq $App.El) { return }
    $op = if ($On) { 1.0 } else { 0.0 }
    if ($App.El.ContainsKey("BrandMark")) { $App.El.BrandMark.Opacity = $op }
    if ($App.El.ContainsKey("BrandGlow")) {
        if ($On) {
            $App.BrandHeld = $false
            if ($App.Animate) {
                Set-UiAnimation -Target $App.El.BrandGlow -Property ([System.Windows.UIElement]::OpacityProperty) -From 0.18 -To 0.4 -Ms 3200 -Forever -AutoReverse
            } else {
                $App.El.BrandGlow.Opacity = 0.28
            }
        } else {
            $App.BrandHeld = $true
            Stop-UiAnimation $App.El.BrandGlow ([System.Windows.UIElement]::OpacityProperty) 0
        }
    } else {
        $App.BrandHeld = -not $On
    }
}

function Get-IntroBrandTarget($App, [double]$W, [double]$H) {
    # Glide destination: header BrandMark image, mapped into IntroHost space.
    try {
        $mark = $App.El.BrandMark
        $introHost = $App.El.IntroHost
        if ($null -ne $mark -and $null -ne $introHost) {
            # Layout may still be settling; prefer Actual*, fall back to Width/Height.
            $mw = [double]$mark.ActualWidth; if ($mw -lt 1) { $mw = [double]$mark.Width }
            $mh = [double]$mark.ActualHeight; if ($mh -lt 1) { $mh = [double]$mark.Height }
            if ($mw -gt 1 -and $mh -gt 1) {
                $tl = $mark.TranslatePoint((New-Object System.Windows.Point(0, 0)), $introHost)
                return @{ X = [double]$tl.X; Y = [double]$tl.Y; W = $mw; H = $mh }
            }
        }
    } catch { }
    @{ X = 34; Y = 10; W = 156; H = 44 }
}

function Build-IntroScene($App) {
    $dir = Get-IntroDir $App
    $scene = $App.El.IntroScene
    $scene.Children.Clear()

    $sky = New-Object System.Windows.Shapes.Rectangle
    $brush = New-Object System.Windows.Media.LinearGradientBrush
    $brush.StartPoint = New-Object System.Windows.Point(0, 0)
    $brush.EndPoint = New-Object System.Windows.Point(0, 1)
    $stops = @(
        (New-Object System.Windows.Media.GradientStop ((Get-IntroColor "#07060D"), 0)),
        (New-Object System.Windows.Media.GradientStop ((Get-IntroColor "#0B0916"), 0.35)),
        (New-Object System.Windows.Media.GradientStop ((Get-IntroColor "#120E22"), 0.55)),
        (New-Object System.Windows.Media.GradientStop ((Get-IntroColor "#1B1430"), 0.72)),
        (New-Object System.Windows.Media.GradientStop ((Get-IntroColor "#2A1A3A"), 0.86)),
        (New-Object System.Windows.Media.GradientStop ((Get-IntroColor "#0F0B1A"), 0.861)),
        (New-Object System.Windows.Media.GradientStop ((Get-IntroColor "#060509"), 1))
    )
    foreach ($s in $stops) { [void]$brush.GradientStops.Add($s) }
    $sky.Fill = $brush
    [void]$scene.Children.Add($sky)

    # Sun: sky-only Canvas with ClipToBounds (Veyra Item { height: horizonY; clip: true }).
    # Children may sit below the canvas height; only the part that crosses into the sky draws.
    $sunBmp = $null
    $sunPath = [IO.Path]::Combine($dir, "intro-sun.png")
    if ([IO.File]::Exists($sunPath)) {
        $sunBmp = New-Object System.Windows.Media.Imaging.BitmapImage
        $sunBmp.BeginInit(); $sunBmp.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        $sunBmp.UriSource = [Uri]::new($sunPath); $sunBmp.EndInit(); $sunBmp.Freeze()
    }
    $sunSky = New-Object System.Windows.Controls.Canvas
    $sunSky.ClipToBounds = $true
    $sunGlow = New-IntroImage ([IO.Path]::Combine($dir, "intro-sun-glow.png"))
    [void]$sunSky.Children.Add($sunGlow)
    $sunBox = New-Object System.Windows.Controls.Canvas
    $sunBox.Opacity = 0.92
    $sunBands = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt 8; $i++) {
        $band = New-Object System.Windows.Shapes.Rectangle
        $bandBrush = New-Object System.Windows.Media.ImageBrush
        if ($null -ne $sunBmp) { $bandBrush.ImageSource = $sunBmp }
        $bandBrush.Stretch = [System.Windows.Media.Stretch]::Fill
        $bandBrush.ViewboxUnits = [System.Windows.Media.BrushMappingMode]::RelativeToBoundingBox
        $bandBrush.ViewportUnits = [System.Windows.Media.BrushMappingMode]::RelativeToBoundingBox
        $bandBrush.Viewport = New-Object System.Windows.Rect(0, 0, 1, 1)
        $bandBrush.Viewbox = New-Object System.Windows.Rect(0, 0, 1, 1)
        $band.Fill = $bandBrush
        [void]$sunBox.Children.Add($band)
        $sunBands.Add(@{ Band = $band; Brush = $bandBrush })
    }
    [void]$sunSky.Children.Add($sunBox)
    [void]$scene.Children.Add($sunSky)

    # Backup cover: if ClipToBounds ever fails, sea paint still hides the under-horizon disc.
    $seaCover = New-Object System.Windows.Shapes.Rectangle
    $seaBrush = New-Object System.Windows.Media.LinearGradientBrush
    $seaBrush.StartPoint = New-Object System.Windows.Point(0, 0)
    $seaBrush.EndPoint = New-Object System.Windows.Point(0, 1)
    $seaStops = @(
        (New-Object System.Windows.Media.GradientStop ((Get-IntroColor "#0F0B1A"), 0)),
        (New-Object System.Windows.Media.GradientStop ((Get-IntroColor "#060509"), 1))
    )
    foreach ($s in $seaStops) { [void]$seaBrush.GradientStops.Add($s) }
    $seaCover.Fill = $seaBrush
    [void]$scene.Children.Add($seaCover)

    $refl = New-Object System.Windows.Controls.Canvas
    $refl.ClipToBounds = $true
    $reflGlow = New-IntroImage ([IO.Path]::Combine($dir, "intro-sun-glow.png"))
    [void]$refl.Children.Add($reflGlow)
    $reflBars = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt 7; $i++) {
        $bar = New-Object System.Windows.Shapes.Rectangle
        $bar.Height = 1.5 + $i * 0.6
        $tone = if ($i % 2) { "#EF8FB0" } else { "#F6B98A" }
        $gb = New-Object System.Windows.Media.LinearGradientBrush
        $gb.StartPoint = New-Object System.Windows.Point(0, 0.5)
        $gb.EndPoint = New-Object System.Windows.Point(1, 0.5)
        [void]$gb.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.Colors]::Transparent, 0)))
        [void]$gb.GradientStops.Add((New-Object System.Windows.Media.GradientStop ((Get-IntroColor $tone), 0.5)))
        [void]$gb.GradientStops.Add((New-Object System.Windows.Media.GradientStop ([System.Windows.Media.Colors]::Transparent, 1)))
        $bar.Fill = $gb
        [void]$refl.Children.Add($bar)
        $reflBars.Add($bar)
    }
    [void]$scene.Children.Add($refl)

    $horizon = New-IntroImage ([IO.Path]::Combine($dir, "intro-horizon.png"))
    [void]$scene.Children.Add($horizon)

    $embers = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt 18; $i++) {
        $em = New-Object System.Windows.Shapes.Ellipse
        $sz = 1.5 + (Get-IntroRnd $i 8) * 2
        $em.Width = $sz; $em.Height = $sz
        $r = Get-IntroRnd $i 9
        $col = if ($r -lt 0.4) { "#F8C79A" } elseif ($r -lt 0.75) { "#F29AC0" } else { "#CDB6F8" }
        $em.Fill = New-Object System.Windows.Media.SolidColorBrush ((Get-IntroColor $col))
        $em.Visibility = "Collapsed"
        [void]$scene.Children.Add($em)
        $embers.Add($em)
    }

    $wmGlow = New-IntroImage ([IO.Path]::Combine($dir, "wordmark-rebar-glow.png"))
    [void]$scene.Children.Add($wmGlow)

    # Two paper layers: RE (far) then BAR (near) — Veyra-style dual slam on hitN / hitV.
    $layers = @(
        @{ Src = "wordmark-rebar-re.png";  Depth = 0; Appear = 160; Land = 639;  Rush = 150; K0 = 0.42; Thud = 0.022; Lag = 0 },
        @{ Src = "wordmark-rebar-bar.png"; Depth = 1; Appear = 600; Land = 1115; Rush = 190; K0 = 0.75; Thud = 0.03;  Lag = 40 }
    )
    $layerImgs = New-Object System.Collections.Generic.List[object]
    foreach ($L in $layers) {
        $img = New-IntroImage ([IO.Path]::Combine($dir, $L.Src))
        $img.Opacity = 0
        [void]$scene.Children.Add($img)
        $layerImgs.Add(@{ Spec = $L; Img = $img })
    }

    $wmFinal = New-IntroImage ([IO.Path]::Combine($dir, "wordmark-rebar.png"))
    $wmFinal.Opacity = 0
    [void]$scene.Children.Add($wmFinal)

    $vignette = New-IntroImage ([IO.Path]::Combine($dir, "intro-vignette.png"))
    [void]$scene.Children.Add($vignette)

    $grainHost = New-Object System.Windows.Controls.Canvas
    $grainHost.ClipToBounds = $true
    $grainHost.Opacity = 0.22
    $grain = New-IntroImage ([IO.Path]::Combine($dir, "intro-grain.png"))
    [void]$grainHost.Children.Add($grain)
    [void]$scene.Children.Add($grainHost)

    $App.IntroVisual = @{
        Sky = $sky; SkyBrush = $brush; SkyStops = $stops
        SunSky = $sunSky
        SunGlow = $sunGlow; SunBox = $sunBox; SunBands = $sunBands
        SeaCover = $seaCover; SeaBrush = $seaBrush; SeaStops = $seaStops
        Refl = $refl; ReflGlow = $reflGlow; ReflBars = $reflBars
        Horizon = $horizon; Embers = $embers
        WmGlow = $wmGlow; Layers = $layerImgs; WmFinal = $wmFinal
        Vignette = $vignette; GrainHost = $grainHost; Grain = $grain
        Aspect = (2159.0 / 694.0)
        LayoutAspect = (1164.0 / 969.0)
        GlowPad = 0.16
    }
}

function Get-IntroMusicElement($App) {
    if ($null -eq $App -or $null -eq $App.El) { return $null }
    if ($App.El.ContainsKey("IntroMusicElement")) { return $App.El.IntroMusicElement }
    $null
}

function Ensure-IntroMciType {
    if ([type]::GetType("RebarIntroMci", $false)) { return }
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class RebarIntroMci {
    [DllImport("winmm.dll", EntryPoint = "mciSendStringW", CharSet = CharSet.Unicode)]
    public static extern int Send(string command, StringBuilder buffer, int bufferSize, IntPtr hwndCallback);
}
"@
}

function Start-IntroMusicMci($App, [string]$Path) {
    # Reliable Win32 fallback when WPF media stays silent.
    try {
        Ensure-IntroMciType
        [void][RebarIntroMci]::Send("close IntroMus", $null, 0, [IntPtr]::Zero)
        $open = [RebarIntroMci]::Send("open `"$Path`" type mpegvideo alias IntroMus", $null, 0, [IntPtr]::Zero)
        if ($open -ne 0) {
            $open = [RebarIntroMci]::Send("open `"$Path`" alias IntroMus", $null, 0, [IntPtr]::Zero)
        }
        if ($open -ne 0) { return $false }
        # Loop in the background for the whole launcher session (repeat = digitalvideo).
        $play = [RebarIntroMci]::Send("play IntroMus repeat", $null, 0, [IntPtr]::Zero)
        if ($play -ne 0) {
            $play = [RebarIntroMci]::Send("play IntroMus", $null, 0, [IntPtr]::Zero)
        }
        if ($play -ne 0) {
            [void][RebarIntroMci]::Send("close IntroMus", $null, 0, [IntPtr]::Zero)
            return $false
        }
        $App.IntroMusic = "mci"
        $App.IntroMusicKind = "mci"
        $App.IntroMusicSession = $true
        $App.IntroMusicStarted = $true
        $App.IntroMusicPaused = $false
        $App.IntroMusicPath = $Path
        Set-IntroMusicVolume $App (Get-IntroMusicVolume $App)
        Show-IntroMusicPanel $App
        return $true
    } catch { return $false }
}

function Invoke-UiIntroMusicOpened($App, $Control, $Info) {
    if ($null -eq $App -or -not $App.IntroMusicSession) { return }
    $player = $App.IntroMusic
    if ($null -eq $player -or $player -eq "mci") { return }
    try {
        $vol = Get-IntroMusicVolume $App
        $player.Volume = $vol
        $player.IsMuted = $false
        $player.Play()
        $App.IntroMusicStarted = $true
        $App.IntroMusicPaused = $false
        Show-IntroMusicPanel $App
    } catch {
        try { Set-Status $App "Startup music play failed: $($_.Exception.Message)" "warn" } catch { }
    }
}

function Invoke-UiIntroMusicFailed($App, $Control, $Info) {
    if ($null -eq $App) { return }
    $path = ""
    try { $path = [string]$App.IntroMusicPath } catch { }
    $msg = "Startup music failed to open."
    try {
        if ($null -ne $Info -and $null -ne $Info.ErrorException) {
            $msg = "Startup music: $($Info.ErrorException.Message)"
        }
    } catch { }
    # Fall back to MCI before giving up.
    if ($path -ne "" -and (Start-IntroMusicMci $App $path)) {
        try { Set-Status $App "Startup music via MCI." "ok" } catch { }
        return
    }
    $App.IntroMusicSession = $false
    $App.IntroMusicStarted = $null
    try { Set-Status $App $msg "warn" } catch { }
}

function Loop-IntroMusic($App, $Player = $null) {
    # Restart from the top; keep the session and panel alive for the whole launch.
    if ($null -eq $App -or -not $App.IntroMusicSession) { return }
    if ($App.IntroMusicPaused) { return }
    try {
        if ($null -eq $Player) { $Player = $App.IntroMusic }
        if ($Player -eq "mci" -or [string]$App.IntroMusicKind -eq "mci") {
            Ensure-IntroMciType
            $rc = [RebarIntroMci]::Send("play IntroMus from 0 repeat", $null, 0, [IntPtr]::Zero)
            if ($rc -ne 0) {
                $rc = [RebarIntroMci]::Send("seek IntroMus to start", $null, 0, [IntPtr]::Zero)
                if ($rc -eq 0) { [void][RebarIntroMci]::Send("play IntroMus repeat", $null, 0, [IntPtr]::Zero) }
                else { [void][RebarIntroMci]::Send("play IntroMus from 0", $null, 0, [IntPtr]::Zero) }
            }
            return
        }
        if ($null -eq $Player) { return }
        $Player.Position = [TimeSpan]::Zero
        $Player.Play()
    } catch { }
}

function Invoke-UiIntroMusicEnded($App, $Control, $Info) {
    Loop-IntroMusic $App $Control
}

function Invoke-UiIntroMusicRetry($App, $Control, $Info) {
    if ($null -eq $App -or $null -eq $App.IntroMusicRetry) { return }
    if (-not $App.IntroMusicSession -or $App.IntroMusicStarted) {
        try { $App.IntroMusicRetry.Stop() } catch { }
        return
    }
    $App.IntroMusicRetryN = 1 + [int]$App.IntroMusicRetryN
    $player = $App.IntroMusic
    if ($null -ne $player -and $player -ne "mci") {
        try {
            if ($player.NaturalDuration.HasTimeSpan) {
                $vol = Get-IntroMusicVolume $App
                $player.Volume = $vol
                $player.IsMuted = $false
                $player.Play()
                $App.IntroMusicStarted = $true
                $App.IntroMusicPaused = $false
                try { $App.IntroMusicRetry.Stop() } catch { }
                Show-IntroMusicPanel $App
                return
            }
        } catch { }
    }
    if ([int]$App.IntroMusicRetryN -ge 4) {
        try { $App.IntroMusicRetry.Stop() } catch { }
        $path = ""
        try { $path = [string]$App.IntroMusicPath } catch { }
        if ($path -ne "" -and -not (Start-IntroMusicMci $App $path)) {
            try { Set-Status $App "Startup music did not start." "warn" } catch { }
        }
    }
}

function Start-IntroMusic($App) {
    if (-not (Test-ShouldPlayIntroMusic $App)) { return }
    $path = Get-IntroMusicPath $App
    if ($path -eq "") {
        try { Set-Status $App "Startup music missing (ui/intro/media/startup-music.mp3)." "warn" } catch { }
        return
    }
    $full = [IO.FileInfo]::new($path).FullName
    $App.IntroMusicPath = $full
    try {
        if ($null -ne $App.IntroMusic -and $App.IntroMusic -ne "mci") {
            try { $App.IntroMusic.Stop() } catch { }
            try { $App.IntroMusic.Close() } catch { }
        }
        if ($App.IntroMusic -eq "mci") {
            try { Ensure-IntroMciType; [void][RebarIntroMci]::Send("close IntroMus", $null, 0, [IntPtr]::Zero) } catch { }
        }
        # MediaPlayer (not MediaElement-in-Collapsed-host): Open is async; Play after MediaOpened.
        $player = New-Object System.Windows.Media.MediaPlayer
        $App.IntroMusic = $player
        $App.IntroMusicKind = "MediaPlayer"
        $App.IntroMusicSession = $true
        $App.IntroMusicStarted = $null
        $App.IntroMusicPaused = $false
        $vol = Get-IntroMusicVolume $App
        $player.Volume = $vol
        $player.IsMuted = $false
        $player.add_MediaOpened({
            param($sender, $e)
            $a = Get-RebarApp
            if ($null -eq $a -or -not $a.IntroMusicSession) { return }
            if ($a.IntroMusic -ne $sender) { return }
            try {
                $sender.Volume = (Get-IntroMusicVolume $a)
                $sender.IsMuted = $false
                $sender.Play()
                $a.IntroMusicStarted = $true
                $a.IntroMusicPaused = $false
                Show-IntroMusicPanel $a
            } catch { }
        })
        $player.add_MediaFailed({
            param($sender, $e)
            $a = Get-RebarApp
            if ($null -eq $a) { return }
            Invoke-UiIntroMusicFailed $a $sender $e
        })
        $player.add_MediaEnded({
            param($sender, $e)
            $a = Get-RebarApp
            if ($null -eq $a -or -not $a.IntroMusicSession) { return }
            if ($a.IntroMusic -ne $sender) { return }
            Loop-IntroMusic $a $sender
        })
        $uri = New-Object System.Uri -ArgumentList $full
        $player.Open($uri)
        Show-IntroMusicPanel $App
        # If MediaOpened is slow/missed, retry Play then MCI.
        if ($null -eq $App.IntroMusicRetry) {
            $App.IntroMusicRetry = New-Object System.Windows.Threading.DispatcherTimer
            $App.IntroMusicRetry.Interval = [TimeSpan]::FromMilliseconds(250)
            Add-UiHandler $App.IntroMusicRetry "Tick" "Invoke-UiIntroMusicRetry"
        }
        $App.IntroMusicRetryN = 0
        $App.IntroMusicRetry.Stop()
        $App.IntroMusicRetry.Start()
    } catch {
        if (-not (Start-IntroMusicMci $App $full)) {
            $App.IntroMusic = $null
            $App.IntroMusicSession = $false
            $App.IntroMusicStarted = $null
            try { Set-Status $App "Startup music error: $($_.Exception.Message)" "warn" } catch { }
        }
    }
}

function Get-IntroMusicMs($App) {
    if (-not $App.IntroMusicSession) { return -1 }
    if ($null -eq $App.IntroMusicStarted) { return -1 }
    try {
        if ($App.IntroMusic -eq "mci" -or [string]$App.IntroMusicKind -eq "mci") {
            Ensure-IntroMciType
            $buf = New-Object System.Text.StringBuilder 64
            $rc = [RebarIntroMci]::Send("status IntroMus position", $buf, $buf.Capacity, [IntPtr]::Zero)
            if ($rc -ne 0) { return -1 }
            $pos = 0.0
            if ([double]::TryParse($buf.ToString(), [ref]$pos)) { return $pos }
            return -1
        }
        $el = $App.IntroMusic
        if ($null -eq $el) { return -1 }
        $ms = [double]$el.Position.TotalMilliseconds
        if ($ms -lt 0) { return -1 }
        return $ms
    } catch { return -1 }
}

function Get-IntroMusicVolume($App) {
    $v = 0.9
    try {
        if ($null -ne $App -and $null -ne $App.IntroMusicVolume) { $v = [double]$App.IntroMusicVolume }
    } catch { }
    if ($v -lt 0) { $v = 0 }
    if ($v -gt 1) { $v = 1 }
    return $v
}

function Show-IntroMusicPanel($App) {
    if ($null -eq $App -or $null -eq $App.El) { return }
    if (-not $App.El.ContainsKey("IntroMusicPanel")) { return }
    try {
        $App.El.IntroMusicPanel.Visibility = "Visible"
        Update-IntroMusicToggleChrome $App
        if ($App.El.ContainsKey("IntroMusicVolume") -and -not $App.IntroMusicVolumeUi) {
            $want = Get-IntroMusicVolume $App
            $have = [double]$App.El.IntroMusicVolume.Value
            if ([math]::Abs($want - $have) -gt 0.001) {
                $App.IntroMusicVolumeUi = $true
                try { $App.El.IntroMusicVolume.Value = $want } finally { $App.IntroMusicVolumeUi = $false }
            }
        }
    } catch { }
}

function Hide-IntroMusicPanel($App) {
    if ($null -eq $App -or $null -eq $App.El) { return }
    if ($App.El.ContainsKey("IntroMusicPanel")) {
        try { $App.El.IntroMusicPanel.Visibility = "Collapsed" } catch { }
    }
}

function Update-IntroMusicToggleChrome($App) {
    if ($null -eq $App -or -not $App.El.ContainsKey("IntroMusicToggle")) { return }
    $paused = [bool]$App.IntroMusicPaused
    try {
        # Play (E768) when paused; Pause (E769) while playing.
        $App.El.IntroMusicToggle.Content = if ($paused) { [string][char]0xE768 } else { [string][char]0xE769 }
        $App.El.IntroMusicToggle.ToolTip = if ($paused) { "Play startup music" } else { "Pause startup music" }
    } catch { }
}

function Set-IntroMusicVolume($App, [double]$Volume) {
    if ($null -eq $App) { return }
    if ($Volume -lt 0) { $Volume = 0 }
    if ($Volume -gt 1) { $Volume = 1 }
    $App.IntroMusicVolume = $Volume
    try {
        if ($App.IntroMusic -eq "mci" -or [string]$App.IntroMusicKind -eq "mci") {
            Ensure-IntroMciType
            $mciVol = [int][math]::Round($Volume * 1000)
            [void][RebarIntroMci]::Send("setaudio IntroMus volume to $mciVol", $null, 0, [IntPtr]::Zero)
        } elseif ($null -ne $App.IntroMusic -and $App.IntroMusic -ne "mci") {
            $App.IntroMusic.Volume = $Volume
            $App.IntroMusic.IsMuted = ($Volume -le 0.001)
        }
        $el = Get-IntroMusicElement $App
        if ($null -ne $el) {
            $el.Volume = $Volume
            $el.IsMuted = ($Volume -le 0.001)
        }
    } catch { }
}

function Pause-IntroMusic($App) {
    if ($null -eq $App -or -not $App.IntroMusicSession) { return }
    try {
        if ($App.IntroMusic -eq "mci" -or [string]$App.IntroMusicKind -eq "mci") {
            Ensure-IntroMciType
            [void][RebarIntroMci]::Send("pause IntroMus", $null, 0, [IntPtr]::Zero)
        } elseif ($null -ne $App.IntroMusic) {
            $App.IntroMusic.Pause()
        }
        $App.IntroMusicPaused = $true
        # Keep FollowMusic: a frozen music position holds the intro clock (Veyra).
        Update-IntroMusicToggleChrome $App
    } catch { }
}

function Resume-IntroMusic($App) {
    if ($null -eq $App -or -not $App.IntroMusicSession) { return }
    try {
        if ($App.IntroMusic -eq "mci" -or [string]$App.IntroMusicKind -eq "mci") {
            Ensure-IntroMciType
            $rc = [RebarIntroMci]::Send("resume IntroMus", $null, 0, [IntPtr]::Zero)
            if ($rc -ne 0) {
                $rc = [RebarIntroMci]::Send("play IntroMus repeat", $null, 0, [IntPtr]::Zero)
                if ($rc -ne 0) { [void][RebarIntroMci]::Send("play IntroMus", $null, 0, [IntPtr]::Zero) }
            }
        } elseif ($null -ne $App.IntroMusic) {
            $App.IntroMusic.Play()
        }
        $App.IntroMusicPaused = $false
        if ($null -ne $App.Intro -and $App.Intro.Running) { $App.Intro.FollowMusic = $true }
        Update-IntroMusicToggleChrome $App
    } catch { }
}

function Stop-IntroMusic($App, [switch]$SessionOnly) {
    if ($null -ne $App.IntroMusicRetry) {
        try { $App.IntroMusicRetry.Stop() } catch { }
    }
    if ($App.IntroMusic -eq "mci" -or [string]$App.IntroMusicKind -eq "mci") {
        try {
            Ensure-IntroMciType
            [void][RebarIntroMci]::Send("stop IntroMus", $null, 0, [IntPtr]::Zero)
            [void][RebarIntroMci]::Send("close IntroMus", $null, 0, [IntPtr]::Zero)
        } catch { }
    } elseif ($null -ne $App.IntroMusic) {
        try { $App.IntroMusic.Stop() } catch { }
        try { $App.IntroMusic.Close() } catch { }
    }
    # Also clear optional MediaElement if present.
    $el = Get-IntroMusicElement $App
    if ($null -ne $el) {
        try { $el.Stop() } catch { }
        try { $el.Close() } catch { }
        try { $el.Source = $null } catch { }
    }
    $App.IntroMusic = $null
    $App.IntroMusicKind = $null
    $App.IntroMusicSession = $false
    $App.IntroMusicStarted = $null
    $App.IntroMusicPaused = $false
    Hide-IntroMusicPanel $App
}

function Ensure-IntroHandlers($App) {
    if ($App.IntroHandlersWired) { return }
    $e = $App.El
    if ($e.ContainsKey("IntroHost")) {
        Add-UiHandler $e.IntroHost "MouseLeftButtonDown" "Invoke-UiIntroSkip"
        Add-UiHandler $e.IntroHost "PreviewKeyDown" "Invoke-UiIntroSkip"
    }
    if ($e.ContainsKey("IntroMusicToggle")) { Add-UiHandler $e.IntroMusicToggle "Click" "Invoke-UiIntroMusicToggle" }
    if ($e.ContainsKey("IntroMusicVolume")) { Add-UiHandler $e.IntroMusicVolume "ValueChanged" "Invoke-UiIntroMusicVolume" }
    $App.IntroHandlersWired = $true
}

function Enter-IntroHold($App) {
    # Before the window's first paint: when the intro will play, the intro's own backdrop covers
    # the launcher from the first frame, so the launcher is never seen before the intro. The scene
    # is then built with Show-Intro before the window is shown.
    if (-not (Test-ShouldShowIntro $App)) { return $false }
    $e = $App.El
    $e.IntroHost.Visibility = "Visible"
    $e.IntroHost.Opacity = 1
    if ($e.ContainsKey("IntroSkipHint")) { $e.IntroSkipHint.Opacity = 0 }
    Set-BrandMarkVisible $App $false
    $App.IntroHeld = $true
    $true
}

function Exit-IntroHold($App) {
    # The intro did not start after all: uncover the launcher.
    if ($null -eq $App -or -not [bool]$App.IntroHeld) { return }
    $App.IntroHeld = $false
    if ($null -ne $App.Intro -and $App.Intro.Running) { return }
    if ($App.El.ContainsKey("IntroHost")) { $App.El.IntroHost.Visibility = "Collapsed" }
    Set-BrandMarkVisible $App $true
}

function Show-Intro($App) {
    Ensure-IntroHandlers $App
    if (-not (Test-ShouldShowIntro $App)) {
        # Music still plays once even without the animation (Veyra behaviour).
        Start-IntroMusic $App
        return $false
    }
    # Open music first so MediaPlayer can MediaOpened before the clock needs it (Veyra
    # prepares+plays startup music before the dusk intro FrameAnimation starts).
    Start-IntroMusic $App
    Build-IntroScene $App
    $e = $App.El
    # Hide the header logo until the intro glides onto it (Veyra introHold).
    Set-BrandMarkVisible $App $false
    $App.Intro = @{
        Ms = 0.0; Speed = 1.0; Total = 3262.0
        HitN = 639.0; HitR = 789.0; HitV = 1115.0
        LandAt = 1115.0; HandoffAt = 2700.0
        Running = $true; Dismissing = $false
        FollowMusic = $false; Waited = 0.0
        LastTick = [datetime]::UtcNow
        Frames = 0
        BrandRevealed = $false
    }
    $e.IntroHost.Visibility = "Visible"
    $e.IntroHost.Opacity = 1
    $e.IntroSkipHint.Opacity = 0
    $e.IntroSkipHint.Text = "Click or press any key to skip"
    try { [void]$e.IntroHost.Focus() } catch { }

    # Dusk follows music when a session is active (hold until position is available).
    $App.Intro.FollowMusic = [bool]$App.IntroMusicSession

    if ($null -eq $App.IntroTimer) {
        # Render priority so a background status tick cannot hold the dusk frames.
        $App.IntroTimer = New-Object System.Windows.Threading.DispatcherTimer ([System.Windows.Threading.DispatcherPriority]::Render)
        # ~30 fps: a 16 ms PowerShell tick floods the dispatcher (Win32 "Not enough quota"
        # on HwndTarget.UpdateWindowSettings) because each frame does heavy PS→WPF work.
        $App.IntroTimer.Interval = [TimeSpan]::FromMilliseconds(33)
        Add-UiHandler $App.IntroTimer "Tick" "Invoke-UiIntroTick"
    } else {
        $App.IntroTimer.Interval = [TimeSpan]::FromMilliseconds(33)
    }
    $App.IntroTickBusy = $false
    # Run each phase of the scene once while the launcher is still covered, so the first live
    # frame of the sun, the slam and the glide does not pay for PowerShell's first-use cost.
    foreach ($warmMs in @(150.0, 700.0, 1150.0, 1500.0, 2000.0, 2500.0)) {
        $App.Intro.Ms = $warmMs
        try { Update-IntroFrame $App } catch { }
    }
    $App.Intro.Ms = 0.0
    try { Update-IntroFrame $App } catch { }
    $App.Intro.LastTick = [datetime]::UtcNow
    $App.IntroTimer.Start()
    $true
}

function Complete-IntroFollowUp($App) {
    if ($null -eq $App) { return }
    Update-ReadyState $App
    if ($App.Animate) { Start-UiAmbientMotion $App }
    try { Set-PlayBackground $App } catch { }
    if ($App.BootStatusPending) { Start-UiDeferredBoot $App }
    if ([bool]$App.PageLoadBusy) { Request-UiPageLoadPump $App }
    Request-UiRecommendationPrompt $App
    if (-not $App.Headless -and -not $App.BootStatusPending -and [int]$App.BootSlice -ge 5) {
        if (Test-ShouldShowD3d12Notice $App) { Show-D3d12InstallNotice $App }
        if (Test-ShouldShowRuntimeSdkNotice $App) { Show-RuntimeSdkNotice $App }
    }
}

function Stop-Intro($App, [switch]$Immediate) {
    if ($null -eq $App.Intro) { return }
    if ($App.Intro.Dismissing -and -not $Immediate) { return }
    $App.Intro.Running = $false
    $App.Intro.Dismissing = $true
    # The launcher's motion was made ready behind the intro; it starts as the intro dissolves,
    # from the state the launcher is already in.
    if ($App.Animate) { try { Start-UiAmbientMotion $App } catch { } }
    # Real header logo sits under the dissolving intro (Veyra revealHome).
    Set-BrandMarkVisible $App $true
    if ($null -ne $App.IntroTimer) { $App.IntroTimer.Stop() }
    $hostEl = $App.El.IntroHost
    if ($Immediate -or -not $App.Animate) {
        Stop-UiAnimation $hostEl ([System.Windows.UIElement]::OpacityProperty) 1
        $hostEl.Visibility = "Collapsed"
        if ($null -ne $App.El.IntroScene) { $App.El.IntroScene.Children.Clear() }
        $App.Intro = $null
        $App.IntroVisual = $null
        Complete-IntroFollowUp $App
        return
    }
    Set-UiAnimation -Target $hostEl -Property ([System.Windows.UIElement]::OpacityProperty) -From ([double]$hostEl.Opacity) -To 0 -Ms 220 -Ease
    if ($null -eq $App.IntroHideTimer) {
        $App.IntroHideTimer = New-Object System.Windows.Threading.DispatcherTimer
        $App.IntroHideTimer.Interval = [TimeSpan]::FromMilliseconds(230)
        Add-UiHandler $App.IntroHideTimer "Tick" "Invoke-UiIntroHide"
    }
    $App.IntroHideTimer.Stop()
    $App.IntroHideTimer.Start()
}

function Invoke-UiIntroHide($App, $Control, $Info) {
    if ($null -ne $App.IntroHideTimer) { $App.IntroHideTimer.Stop() }
    Set-BrandMarkVisible $App $true
    if ($null -ne $App.El -and $App.El.ContainsKey("IntroHost")) {
        Stop-UiAnimation $App.El.IntroHost ([System.Windows.UIElement]::OpacityProperty) 1
        $App.El.IntroHost.Visibility = "Collapsed"
    }
    if ($null -ne $App.El -and $App.El.ContainsKey("IntroScene")) { $App.El.IntroScene.Children.Clear() }
    $App.Intro = $null
    $App.IntroVisual = $null
    Complete-IntroFollowUp $App
}

function Invoke-UiIntroMusicToggle($App, $Control, $Info) {
    if ($null -eq $App -or -not $App.IntroMusicSession) { return }
    if ($App.IntroMusicPaused) { Resume-IntroMusic $App }
    else { Pause-IntroMusic $App }
}

function Request-IntroMusicVolumeSave($App) {
    # The slider's volume goes into the settings file, so the next start plays at it. A drag fires many
    # changes: the file is written once, 400 ms after the last (and at once when the window closes).
    if ($null -eq $App -or $null -eq $App.Settings) { return }
    $App.Settings.IntroMusicVolume = [math]::Round((Get-IntroMusicVolume $App), 2)
    if ($App.Headless) { Save-AppSettings $App; return }
    if ($null -eq $App.IntroVolumeSaveTimer) {
        $App.IntroVolumeSaveTimer = New-Object System.Windows.Threading.DispatcherTimer
        $App.IntroVolumeSaveTimer.Interval = [TimeSpan]::FromMilliseconds(400)
        Add-UiHandler $App.IntroVolumeSaveTimer "Tick" "Invoke-UiIntroVolumeSaveTick"
    }
    $App.IntroVolumeSaveTimer.Stop()
    $App.IntroVolumeSaveTimer.Start()
}

function Invoke-UiIntroVolumeSaveTick($App, $Control, $Info) { Complete-IntroMusicVolumeSave $App }

function Complete-IntroMusicVolumeSave($App) {
    # Writes a volume change that is still waiting for its timer (no-op otherwise).
    if ($null -eq $App -or $null -eq $App.IntroVolumeSaveTimer -or -not $App.IntroVolumeSaveTimer.IsEnabled) { return }
    $App.IntroVolumeSaveTimer.Stop()
    Save-AppSettings $App
}

function Invoke-UiIntroMusicVolume($App, $Control, $Info) {
    if ($null -eq $App -or $App.IntroMusicVolumeUi) { return }
    if (-not $App.El.ContainsKey("IntroMusicVolume")) { return }
    try {
        $App.IntroMusicVolumeUi = $true
        Set-IntroMusicVolume $App ([double]$App.El.IntroMusicVolume.Value)
        Request-IntroMusicVolumeSave $App
    } finally {
        $App.IntroMusicVolumeUi = $false
    }
}

function Invoke-UiIntroSkip($App, $Control, $Info) {
    if ($null -eq $App.Intro -or -not $App.Intro.Running) { return }
    if ($App.Intro.Dismissing) { return }
    if ($null -ne $Info -and $Info.PSObject.Properties["Handled"]) {
        try { $Info.Handled = $true } catch { }
    }
    # Ignore clicks on the music panel (it has its own handlers).
    if ($null -ne $Control -and $App.El.ContainsKey("IntroMusicPanel") -and $Control -eq $App.El.IntroMusicPanel) { return }
    if ($null -ne $Control -and $App.El.ContainsKey("IntroMusicToggle") -and $Control -eq $App.El.IntroMusicToggle) { return }
    if ([double]$App.Intro.Ms -lt [double]$App.Intro.LandAt) {
        Stop-Intro $App
        return
    }
    if ([double]$App.Intro.Ms -lt [double]$App.Intro.HandoffAt) { $App.Intro.Ms = [double]$App.Intro.HandoffAt }
    $App.Intro.FollowMusic = $false
    $App.Intro.Speed = 2.5
}

function Invoke-UiIntroTick($App, $Control, $Info) {
    $st = $App.Intro
    if ($null -eq $st -or -not $st.Running -or $st.Dismissing) { return }
    # Skip overlapping ticks — a slow frame must not queue more work (message-queue quota).
    if ($App.IntroTickBusy) { return }
    $App.IntroTickBusy = $true
    try {
        $now = [datetime]::UtcNow
        $dt = ($now - [datetime]$st.LastTick).TotalMilliseconds
        if ($dt -lt 0) { $dt = 33 }
        # Follow real time. A hitch must not play the rest of the intro in slow motion.
        # Music still leads when a position is available.
        if ($dt -gt 120) { $dt = 120 }
        $st.LastTick = $now
        $st.Frames++

        $step = $dt
        $next = [double]$st.Ms + $step * [double]$st.Speed
        # Veyra DuskIntro: music leads the clock — next = max(ms, music).
        if ($st.FollowMusic) {
            $music = Get-IntroMusicMs $App
            if ($music -ge 0) {
                $next = [math]::Max([double]$st.Ms, $music)
            } else {
                $st.Waited = [double]$st.Waited + $step
                # Hold while MediaPlayer is still opening (Veyra prepares music before start).
                if ($App.IntroMusicSession -and $null -eq $App.IntroMusicStarted) {
                    $next = [double]$st.Ms
                } elseif ([double]$st.Waited -lt 700) {
                    $next = [double]$st.Ms
                } else {
                    $st.FollowMusic = $false
                }
            }
        }
        $st.Ms = [math]::Min([double]$st.Total, $next)
        Update-IntroFrame $App
        if ([double]$st.Ms -ge [double]$st.Total) { Stop-Intro $App }

        if ($App.IntroMusicSession -and $null -ne $App.IntroMusicStarted) {
            $ms = Get-IntroMusicMs $App
            if ($ms -lt 0 -and -not $App.IntroMusicPaused) { Hide-IntroMusicPanel $App }
            else { Show-IntroMusicPanel $App }
        }
    } catch {
        # Keep the window alive; a render/tick failure must not open another HWND dialog mid-frame.
        try { if ($null -ne $App.IntroTimer) { $App.IntroTimer.Stop() } } catch { }
        try { Set-Status $App "Intro tick failed: $($_.Exception.Message)" "warn" } catch { }
    } finally {
        $App.IntroTickBusy = $false
    }
}

function Set-IntroCanvasPos($El, [double]$X, [double]$Y, [double]$W, [double]$H) {
    if ($null -eq $El) { return }
    [System.Windows.Controls.Canvas]::SetLeft($El, $X)
    [System.Windows.Controls.Canvas]::SetTop($El, $Y)
    if ($W -ge 0) { $El.Width = $W }
    if ($H -ge 0) { $El.Height = $H }
}

function Get-IntroLayerRect($st, [double]$W, [double]$H, [double]$heroW, [double]$heroH, [double]$horizonY, [double]$camera, [double]$shakeX, [double]$shakeY, $target, [double]$depth, [double]$appear, [double]$land, [double]$rush, [double]$k0, [double]$thud, [double]$lag) {
    $ms = [double]$st.Ms
    $hand = [double]$st.HandoffAt
    $total = [double]$st.Total
    $hitV = [double]$st.HitV
    $g = Get-IntroInOutQuart (Get-IntroSpan $ms ($hand + $lag) $total)
    $hold = (Get-IntroInOutSine (Get-IntroSpan $ms $hitV $hand)) * (1 - $g)
    $k = (1 + (Get-IntroLanding $ms $appear $land $rush $k0 $thud)) * (1 + 0.024 * (1 + 1.3 * $depth) * $hold) * (1 + ($camera - 1) * (1 - $g))
    $bw = $heroW * $k
    $bh = $heroH * $k
    $x = $W / 2 - $bw / 2 - $heroW * 0.014 * $depth * $hold + $shakeX * (0.6 + 0.4 * $depth)
    $y = $horizonY - $bh - $heroH * 0.006 * $depth * $hold + $shakeY * (0.6 + 0.4 * $depth)
    @{
        X = (Get-IntroMix $x ([double]$target.X) $g)
        Y = (Get-IntroMix $y ([double]$target.Y) $g)
        W = (Get-IntroMix $bw ([double]$target.W) $g)
        H = (Get-IntroMix $bh ([double]$target.H) $g)
    }
}

function Update-IntroFrame($App) {
    $st = $App.Intro
    $v = $App.IntroVisual
    if ($null -eq $st -or $null -eq $v) { return }
    $introHost = $App.El.IntroHost
    $W = [double]$introHost.ActualWidth
    $H = [double]$introHost.ActualHeight
    if ($W -lt 2) { $W = [double]$App.Window.ActualWidth }
    if ($H -lt 2) { $H = [double]$App.Window.ActualHeight }
    if ($W -lt 2) { $W = 1120 }
    if ($H -lt 2) { $H = 740 }

    $ms = [double]$st.Ms
    $hitN = [double]$st.HitN; $hitR = [double]$st.HitR; $hitV = [double]$st.HitV
    $hand = [double]$st.HandoffAt; $total = [double]$st.Total

    $warm = Get-IntroInOutSine (Get-IntroSpan $ms $hitV 2600)
    $horizonOn = Get-IntroOutExpo (Get-IntroSpan $ms $hitV ($hitV + 320))
    $glide = Get-IntroInOutQuart (Get-IntroSpan $ms $hand $total)
    # Veyra: sunUp = max(0, outCubic(at(1250, 2650)) - inOutCubic(at(handoff, handoff+450)))
    # Use 0.0 — [math]::Max(0, double) binds Max(int,int) and truncates the rise to 0/1.
    $sunUp = [math]::Max(0.0,
        (Get-IntroOutCubic (Get-IntroSpan $ms 1250.0 2650.0)) -
        (Get-IntroInOutCubic (Get-IntroSpan $ms $hand ($hand + 450.0))))
    $lights = 1 - (Get-IntroInOutSine (Get-IntroSpan $ms ($hand + 50) ($hand + 380)))
    $sceneA = 1 - (Get-IntroInOutSine (Get-IntroSpan $ms ($hand + 120) $total))

    # Two layers (RE/BAR) land on hitN / hitV; keep a light mid kick on the music's 0.79 beat.
    $camera = 1 + (Get-IntroKick $ms $hitN 0.012) + (Get-IntroKick $ms $hitR 0.01) + (Get-IntroKick $ms $hitV 0.035)
    $shakeX = (Get-IntroShake $ms $hitN 1.5 46 0) + (Get-IntroShake $ms $hitV 3.5 46 0)
    $shakeY = (Get-IntroShake $ms $hitN 1 38 1) + (Get-IntroShake $ms $hitV 2.5 38 1)

    # Scene geometry matches Veyra's dusk layout aspect (1164/969) so sun/horizon scale 1:1.
    $layoutAspect = [double]$v.LayoutAspect
    $sceneHeroH = [math]::Round([math]::Min($H * 0.44, $W * 0.5 / $layoutAspect))
    $horizonY = [math]::Round($H * 0.43 + $sceneHeroH / 2.0)
    $sunD = [math]::Round($sceneHeroH * 1.42)
    # Veyra: sunCentreY = mix(horizonY + sunD*0.55, horizonY - sunD*0.30, sunUp)
    $sunCentreY = Get-IntroMix ($horizonY + $sunD * 0.55) ($horizonY - $sunD * 0.30) $sunUp

    # RE|BAR wordmark plates use their own wide aspect; feet still rest on horizonY.
    $wmAspect = [double]$v.Aspect
    $heroH = [math]::Round([math]::Min($H * 0.44, $W * 0.5 / $wmAspect))
    $heroW = [math]::Round($heroH * $wmAspect)
    if ($heroW -gt $W * 0.82) {
        $heroW = [math]::Round($W * 0.82)
        $heroH = [math]::Round($heroW / $wmAspect)
    }
    $target = Get-IntroBrandTarget $App $W $H

    if ($App.El.ContainsKey("IntroScene")) {
        $App.El.IntroScene.Width = $W
        $App.El.IntroScene.Height = $H
    }

    $hNorm = $horizonY / [math]::Max(1.0, $H)
    $v.SkyStops[0].Color = Mix-IntroColor "#07060D" "#120F24" $warm
    $v.SkyStops[0].Offset = 0
    $v.SkyStops[1].Color = Mix-IntroColor "#0B0916" "#2A1C46" $warm
    $v.SkyStops[1].Offset = 0.45 * $hNorm
    $v.SkyStops[2].Color = Mix-IntroColor "#120E22" "#5B2C5E" $warm
    $v.SkyStops[2].Offset = 0.75 * $hNorm
    $v.SkyStops[3].Color = Mix-IntroColor "#1B1430" "#9A4670" $warm
    $v.SkyStops[3].Offset = 0.92 * $hNorm
    $v.SkyStops[4].Color = Mix-IntroColor "#2A1A3A" "#C9677E" $warm
    $v.SkyStops[4].Offset = $hNorm
    $v.SkyStops[5].Color = Mix-IntroColor "#0F0B1A" "#3A2148" $warm
    $v.SkyStops[5].Offset = $hNorm + 0.0005
    $v.SkyStops[6].Color = Mix-IntroColor "#060509" "#0D0B19" $warm
    $v.SkyStops[6].Offset = 1
    Set-IntroCanvasPos $v.Sky 0 0 $W $H
    $v.Sky.Opacity = $sceneA

    # Veyra: Item { height: horizonY; clip: true; visible: sunUp > 0 }
    $skyClipH = [math]::Max(1.0, $horizonY)
    Set-IntroCanvasPos $v.SunSky 0 0 $W $skyClipH
    $v.SunSky.ClipToBounds = $true
    $v.SunSky.Clip = New-Object System.Windows.Media.RectangleGeometry (
        New-Object System.Windows.Rect(0, 0, $W, $skyClipH))
    $v.SunSky.Opacity = $lights
    $v.SunSky.Visibility = if ($sunUp -gt 0) { "Visible" } else { "Collapsed" }

    $glowW = $sunD * 1.5
    Set-IntroCanvasPos $v.SunGlow (($W - $glowW) / 2.0) ($sunCentreY - $glowW / 2.0) $glowW $glowW
    $v.SunGlow.Opacity = (Get-IntroClamp01 ($sunUp * 1.25)) * 0.75

    $sunX = ($W - $sunD) / 2.0
    $sunY = $sunCentreY - $sunD / 2.0
    Set-IntroCanvasPos $v.SunBox $sunX $sunY $sunD $sunD
    $v.SunBox.Opacity = 0.92
    $gapPhase = ($ms / 1800.0) % 1.0
    for ($i = 0; $i -lt 8; $i++) {
        if ($i -eq 0) { $v0 = 0.0 }
        else {
            $cPrev = 0.45 + (($i - 1) + $gapPhase) * 0.085
            $sPrev = 0.006 + 0.055 * [math]::Pow((Get-IntroClamp01 (($cPrev - 0.45) / 0.55)), 1.3)
            $v0 = [math]::Min(1.0, $cPrev + $sPrev / 2.0)
        }
        if ($i -eq 7) { $v1 = 1.0 }
        else {
            $cCur = 0.45 + ($i + $gapPhase) * 0.085
            $sCur = 0.006 + 0.055 * [math]::Pow((Get-IntroClamp01 (($cCur - 0.45) / 0.55)), 1.3)
            $v1 = [math]::Min(1.0, $cCur - $sCur / 2.0)
        }
        $slice = [math]::Max(0.0, $v1 - $v0)
        $band = $v.SunBands[$i]
        $bh = $slice * $sunD
        $band.Brush.Viewbox = New-Object System.Windows.Rect(0, $v0, 1, [math]::Max(0.0001, $slice))
        Set-IntroCanvasPos $band.Band 0.0 ($v0 * $sunD) $sunD $bh
        $band.Band.Visibility = if ($bh -gt 0.5) { "Visible" } else { "Collapsed" }
    }

    $seaH = [math]::Max(1.0, $H - $horizonY)
    Set-IntroCanvasPos $v.SeaCover 0 $horizonY $W $seaH
    $v.SeaStops[0].Color = Mix-IntroColor "#0F0B1A" "#3A2148" $warm
    $v.SeaStops[1].Color = Mix-IntroColor "#060509" "#0D0B19" $warm
    $v.SeaCover.Opacity = $sceneA
    $v.SeaCover.Visibility = "Visible"

    Set-IntroCanvasPos $v.Refl 0 $horizonY $W $seaH
    $v.Refl.ClipToBounds = $true
    $v.Refl.Visibility = "Visible"
    $v.Refl.Opacity = if ($sunUp -gt 0) { $lights } else { 0 }
    $rgW = $sunD * 1.4; $rgH = $sunD * 0.42
    Set-IntroCanvasPos $v.ReflGlow (($W - $rgW) / 2) (-$rgH * 0.32) $rgW $rgH
    $v.ReflGlow.Opacity = $sunUp * 0.28
    for ($i = 0; $i -lt 7; $i++) {
        $bar = $v.ReflBars[$i]
        $bw = $sunD * (0.55 - $i * 0.045) * $sunUp * (0.92 + 0.08 * [math]::Sin($ms * 0.005 + $i * 1.9))
        Set-IntroCanvasPos $bar (($W - $bw) / 2 + [math]::Sin($ms * 0.0031 + $i * 2.3) * $sunD * 0.02) (6 + $seaH * 0.55 * [math]::Pow(($i + 1) / 7.0, 1.6)) $bw ($bar.Height)
        $bar.Opacity = (0.7 - $i * 0.075) * $sunUp
    }

    # Horizon flare.
    $hzW = $W * (Get-IntroMix 0.25 0.96 $horizonOn)
    Set-IntroCanvasPos $v.Horizon (($W - $hzW) / 2) ($horizonY - 40) $hzW 80
    $v.Horizon.Opacity = (Get-IntroClamp01 ($horizonOn * 4)) * (0.8 + 0.2 * [math]::Exp(-[math]::Max(0.0, $ms - $hitV) / 180.0)) * $lights
    $v.Horizon.Visibility = if ($ms -ge $hitV) { "Visible" } else { "Collapsed" }

    # Embers.
    for ($i = 0; $i -lt 18; $i++) {
        $born = 1250 + (Get-IntroRnd $i 1) * 1300
        $life = 1000 + (Get-IntroRnd $i 2) * 800
        $age = $ms - $born
        $el = $v.Embers[$i]
        if ($age -le 0 -or $age -ge $life) { $el.Visibility = "Collapsed"; continue }
        $lift = $sceneHeroH / 350
        $x = $W / 2 + ((Get-IntroRnd $i 3) - 0.5) * $sunD * 1.5 + (3 + (Get-IntroRnd $i 5) * 10) * [math]::Sin($age * (0.002 + (Get-IntroRnd $i 6) * 0.002) + (Get-IntroRnd $i 7) * 6.28)
        $y = $horizonY - 6 - (Get-IntroRnd $i 10) * $sceneHeroH * 0.3 - (30 + (Get-IntroRnd $i 4) * 60) * $lift * $age / 1000
        Set-IntroCanvasPos $el $x $y $el.Width $el.Height
        $el.Opacity = [math]::Sin([math]::PI * (Get-IntroClamp01 ($age / $life))) * (0.3 + 0.4 * (Get-IntroRnd $i 11)) * $lights
        $el.Visibility = "Visible"
    }

    # Wordmark glow + layers + final.
    $back = Get-IntroLayerRect $st $W $H $heroW $heroH $horizonY $camera $shakeX $shakeY $target 0 160 $hitN 150 0.42 0.022 0
    $glowPad = [double]$v.GlowPad
    $gX = $back.X - $back.W * $glowPad
    $gY = $back.Y - $back.W * $glowPad
    $gW = $back.W * (1 + 2 * $glowPad)
    $gH = $back.H + 2 * $back.W * $glowPad
    Set-IntroCanvasPos $v.WmGlow $gX $gY $gW $gH
    if ($ms -lt $hand) { $v.WmGlow.Opacity = 0.42 * (Get-IntroOutCubic (Get-IntroSpan $ms $hitV 2400)) }
    else { $v.WmGlow.Opacity = Get-IntroMix 0.42 0.16 $glide }
    $v.WmGlow.Visibility = if ($v.WmGlow.Opacity -gt 0) { "Visible" } else { "Collapsed" }

    foreach ($L in $v.Layers) {
        $s = $L.Spec
        $box = Get-IntroLayerRect $st $W $H $heroW $heroH $horizonY $camera $shakeX $shakeY $target ([double]$s.Depth) ([double]$s.Appear) ([double]$s.Land) ([double]$s.Rush) ([double]$s.K0) ([double]$s.Thud) ([double]$s.Lag)
        Set-IntroCanvasPos $L.Img $box.X $box.Y $box.W $box.H
        $op = Get-IntroOutCubic (Get-IntroSpan $ms ([double]$s.Appear) ([double]$s.Land - [double]$s.Rush * 0.5))
        $L.Img.Opacity = $op
        $L.Img.Visibility = if ($op -gt 0) { "Visible" } else { "Collapsed" }
    }

    Set-IntroCanvasPos $v.WmFinal $target.X $target.Y $target.W $target.H
    # Last frames: intro wordmark = header pixels; then reveal the real BrandMark under it.
    $v.WmFinal.Opacity = Get-IntroSpan $ms ($total - 90) $total
    if (-not $st.BrandRevealed -and ($ms -ge $hand -or $v.WmFinal.Opacity -gt 0)) {
        Set-BrandMarkVisible $App $true
        $st.BrandRevealed = $true
    }

    Set-IntroCanvasPos $v.Vignette 0 0 $W $H
    $v.Vignette.Opacity = $sceneA

    Set-IntroCanvasPos $v.GrainHost 0 0 $W $H
    $v.GrainHost.Opacity = 0.22 * $sceneA
    $grainFrame = [math]::Floor($ms / 42)
    $gx = -(($grainFrame * 97) % 256)
    $gy = -(($grainFrame * 181) % 256)
    Set-IntroCanvasPos $v.Grain $gx $gy ($W + 256) ($H + 256)

    # Skip hint + film use scene fade; do NOT fade IntroHost (that killed the rising sun).
    $App.El.IntroSkipHint.Opacity = 0.4 * (Get-IntroSpan $ms 400 900) * $sceneA
    if ($App.El.ContainsKey("IntroHost") -and -not $st.Dismissing) {
        $App.El.IntroHost.Opacity = 1
    }
}
