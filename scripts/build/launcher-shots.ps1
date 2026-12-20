# launcher-shots.ps1 - renders ten launcher screens for the README gallery.
#
#   powershell -Sta -NoProfile -File scripts\build\launcher-shots.ps1 [-Out <dir>] [-Width 1120] [-Height 860]
#
# Headless (nothing is shown, the game is never started): the launcher's own window is built the way -Shots builds
# it and one screen per capability is rendered. A headless window has no animation, so every accent gradient would
# sit at the same phase; each picture therefore gets its own phase for the shared flowing brushes, the way ten live
# captures would. This PC's folder paths and hardware lines are blurred before each render, so nothing personal is
# published.
#
# Writes <Out>\<name>.png (full size) and <Out>\manifest.tsv (name, title, caption).
# scripts\build\launcher-gallery.py shrinks them into docs\images\readme and writes the README gallery.
[CmdletBinding()]
param(
    [string]$Out = "",
    [double]$Width = 1120,
    [double]$Height = 860
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, "..", ".."))
$launcher = [IO.Path]::Combine($repo, "launcher")
if ($Out -eq "") { $Out = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-launcher-shots") }
if (Test-Path -LiteralPath $Out) { Remove-Item -LiteralPath $Out -Recurse -Force }
[void][IO.Directory]::CreateDirectory($Out)

foreach ($lib in @(Get-ChildItem -LiteralPath ([IO.Path]::Combine($launcher, "lib")) -Filter "*.ps1" -File | Sort-Object Name)) { . $lib.FullName }

$app = New-RebarWindow -AppRoot $launcher -Headless
if ($null -ne $app.Window.Content) { $app.Window.Content = $null }

# Text that names this PC: a drive path, a user profile, the hardware line, the GPU.
$private = [regex]'(?i)[A-Z]:[\\/]|\\\\[^\\ ]+\\|%[A-Z]+%|\bHW:|GeForce|Radeon RX|Arc A\d|RTX \d{4}|GB VRAM|\bJeff\b'
$manifest = New-Object System.Collections.Generic.List[string]
$blurred = New-Object System.Collections.Generic.List[object]
$shot = 0

function Add-PrivacyBlur($Node) {
    $count = [System.Windows.Media.VisualTreeHelper]::GetChildrenCount($Node)
    for ($i = 0; $i -lt $count; $i++) {
        $child = [System.Windows.Media.VisualTreeHelper]::GetChild($Node, $i)
        $text = $null
        if ($child -is [System.Windows.Controls.TextBlock]) { $text = [string]$child.Text }
        elseif ($child -is [System.Windows.Controls.TextBox]) { $text = [string]$child.Text }
        if ($null -ne $text -and $text -ne "" -and $private.IsMatch($text) -and $child.Visibility -eq "Visible") {
            $blurred.Add(@{ Element = $child; Effect = $child.Effect })
            $child.Effect = New-Object System.Windows.Media.Effects.BlurEffect -Property @{ Radius = 6 }
        }
        Add-PrivacyBlur $child
    }
}

function Clear-PrivacyBlur {
    foreach ($b in $blurred) { $b.Element.Effect = $b.Effect }
    $blurred.Clear()
}

function Update-ShotLayout {
    $app.Root.Measure((New-Object System.Windows.Size $Width, $Height))
    $app.Root.Arrange((New-Object System.Windows.Rect 0, 0, $Width, $Height))
    $app.Root.UpdateLayout()
    Invoke-UiPump $app.Root
    $app.Root.UpdateLayout()
}

function Set-GradientPhase([int]$Index) {
    # The flowing accent brushes (card top bars, Primary buttons, Launch, selected chips) at a different point of
    # their loop for each picture; offset 0 and 1 are the same colour, so any phase is seamless.
    $flows = @(
        @{ Key = "Sunset"; Kind = "Sunset"; Offset = 0.08 },
        @{ Key = "SunsetLoop"; Kind = "SunsetLoop"; Offset = 0.31 },
        @{ Key = "SunsetDiagonal"; Kind = "SunsetDiagonal"; Offset = 0.19 },
        @{ Key = "RowPick"; Kind = "RowPick"; Offset = 0.57 },
        @{ Key = "EdgeFlow"; Kind = "EdgeFlow"; Offset = 0.27 }
    )
    foreach ($f in $flows) {
        $brush = New-UiAccentFlowBrush $f.Kind
        $brush.RelativeTransform.X = -1.0 * ((($f.Offset + $Index * 0.29) % 1.0))
        Set-UiResourceBrush $app.Root $f.Key $brush
    }
}

function Save-Shot([string]$Name, [string]$Title, [string]$Caption) {
    $script:shot++
    Set-GradientPhase $script:shot
    Update-ShotLayout
    Add-PrivacyBlur $app.Root
    try {
        [void](Save-UiShot $app.Root ([IO.Path]::Combine($Out, "$Name.png")) $Width $Height)
    } finally { Clear-PrivacyBlur }
    $manifest.Add(("{0}`t{1}`t{2}" -f $Name, $Title, $Caption))
    Write-Host ("  {0}" -f $Name)
}

function Wait-UiWork([int]$Seconds = 25) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $Seconds) {
        Update-UiJobs $app
        if ($null -ne $app.CheckJob) { Update-CheckJob $app }
        Invoke-UiPump $app.Root
        if ($app.Jobs.Count -eq 0 -and $null -eq $app.CheckJob) { break }
        Start-Sleep -Milliseconds 150
    }
    Update-UiJobs $app
    Invoke-UiPump $app.Root
}

function Get-ScrollOf([string]$Page) { $app.El["Page$($Page)Scroll"] }

function Show-GameCategory([string]$Category) {
    # Scrolls Game Settings so the category chips are at the top of the window.
    Show-Page $app "Game"
    $app.GameF1Topic = ""
    Set-GameF1PageVisible $app $Category
    Update-ShotLayout
    $scroll = Get-ScrollOf "Game"
    $y = $app.El.GamePageSegmentButtons.TransformToAncestor($scroll.Content).Transform((New-Object System.Windows.Point 0, 0)).Y
    $scroll.ScrollToVerticalOffset([Math]::Max(0, $y - 24))
}

Write-Host "Launcher"

Show-Page $app "Play"
Save-Shot "play" "Play" "Pick a build and your game folder, check firewall containment, choose a console preset and launch. Run time, memory, free RAM and FPS are live beside it."

Show-Page $app "Setup"
Save-Shot "setup" "PC Setup" "Automatic checks for the GPU, driver, pagefile, GPU scheduling, game files, controller remappers and overlays, with one-click fixes."

Show-Page $app "Saves"
Show-SavesSubTab $app "Backups"
Save-Shot "saves" "Saves" "Back up, lock and restore story saves, with automatic backups before every launch. A library and importer sit on the other tabs."

Show-Page $app "Mods"
Wait-UiWork
Show-ModsSubTab $app "Catalog"
Wait-UiWork
Save-Shot "mods" "Mods" "One-click installs for VISE-based mods and a searchable community catalog, next to a manager for what is installed."

Show-Page $app "PortWatch"
try { $app.PortwatchReport = Get-PortwatchCommunityReport; Update-PortwatchPage $app } catch { Write-Host "  (PortWatch standings not reachable: $($_.Exception.Message))" }
Save-Shot "portwatch" "Port Status" "Live community compatibility rankings from PortWatch, with tester and report counts for every build."

Show-Page $app "Game"
$gs = Get-ScrollOf "Game"
$gs.ScrollToHome()
Save-Shot "game-settings" "Game Settings" "A display picker with an HDR probe, saved profiles, a VRAM Fit estimate and a category for every part of the game."

Show-GameCategory "upscaling"
Save-Shot "upscaling" "Upscaling" "DLSS, FSR and XeSS upscalers, plus one-click downloads for DLSS 5 Neural Rendering, Ray Reconstruction and INT8."

Show-GameCategory "frame-generation"
Save-Shot "frame-generation" "Frame generation" "Frame generation up to 6x, with Streamline, the MFG Unlocker, Reflex 2 Frame Warp, XeSS FG and OptiScaler add-ons."

Show-Page $app "GameFiles"
[void](Start-UiGameCheck $app)
Wait-UiWork
Save-Shot "game-files" "Game Files" "A read-only SHA-256 check of your game files against the known-good list. Nothing is modified."

Show-Page $app "Tools"
Wait-UiWork
Save-Shot "tools" "Build & Tools" "Compile Rebar from source, preload shader pipelines and manage every GPU runtime from one list."

[IO.File]::WriteAllLines([IO.Path]::Combine($Out, "manifest.tsv"), $manifest.ToArray(), (New-Object Text.UTF8Encoding($false)))
Stop-UiJobs $app
Write-Host ("{0} pictures in {1}" -f $manifest.Count, $Out)
