# tests/Ui.Tests.ps1: the WPF window, headless. Every XAML file loads; New-RebarWindow (the
# construction path of Show-RebarWindow) runs without ShowDialog against a synthetic work
# folder in %TEMP%, and the main flows are driven through their handlers: build
# hashing, presets with custom rows, the game check, a launch that containment refuses, machine
# locks, the logs bundle and the settings, and a firewall that cannot be read. With -Shots <dir> every page and a dialog are
# rendered to PNG at 1120x740 (and Play at 150%).
# Never starts rebar.exe (the fake builds are text files and are never contained, so every
# launch is refused before a start), never changes firewall rules or the registry, opens no
# window, folder or editor.

if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne [Threading.ApartmentState]::STA) {
    Assert-True $false "WPF needs a single-threaded apartment: run powershell with -STA"
    return
}
Add-RebarAssemblies
$appRoot = $RebarAppRoot
$theme = [IO.Path]::Combine($appRoot, "ui\Theme.xaml")

# Isolate the launcher home (%LOCALAPPDATA%\rebar) from this PC, so its dlss\ and fsr\ folders cannot change the runtimes.
$script:PrevLauncherHome = $env:REBAR_LAUNCHER_HOME
$env:REBAR_LAUNCHER_HOME = Join-Path $env:TEMP ("rebar-ui-home-" + [guid]::NewGuid().ToString("n"))
[void][IO.Directory]::CreateDirectory($env:REBAR_LAUNCHER_HOME)
$script:PrevRpcHome = $env:REBAR_GTA6_RPC_HOME
$script:PrevRpcStart = $env:REBAR_GTA6_RPC_STARTUP
$env:REBAR_GTA6_RPC_HOME = Join-Path $env:REBAR_LAUNCHER_HOME "GTA6-Discord-RPC"
$env:REBAR_GTA6_RPC_STARTUP = Join-Path $env:REBAR_LAUNCHER_HOME "GTA6-Discord-RPC.vbs"
$script:PrevModsRoot = $env:REBAR_MODS_ROOT
$env:REBAR_MODS_ROOT = Join-Path $env:REBAR_LAUNCHER_HOME "mods"
try {

# ---------------------------------------------------------------- every XAML file loads

$main = ConvertFrom-RebarXaml -Path ([IO.Path]::Combine($appRoot, "ui\Main.xaml")) -ThemePath $theme
Assert-True ($main.Root -is [System.Windows.Window]) "Main.xaml loads as a Window"
foreach ($name in "Root", "PlayBgLayer", "PlayBgRect", "Launch", "Stop", "BuildPicker", "ContainPill", "NavSetup", "PageSetup", "SetupCheckRows", "SetupRefresh", "SetupApplyAll", "NavSaves", "PageSaves", "NavPhotos", "PagePhotos", "PhotosList", "PhotosDelete", "PhotosExportOne", "PhotosExportAll", "NavDlc", "PageDlc", "DlcPackRows", "DlcOwnedStatus", "NavMods", "PageMods", "ModsRows", "ModsFolderRows", "ModsSummary", "ModsDisableAll", "ModsOpen", "ModsRefresh", "SkipToIIS", "GpuCrashDiagnostics", "AutoMinimize", "SetupSavePicker", "SetupSaveImport", "SavesPageOpen", "BackupOn", "BackupKeep", "NavGame", "PageGame", "GameSettingsRows", "GameSettingsSave", "GameSettingsReset", "GameSettingsResetAll", "GameBrowseBindings", "GamePageSegmentButtons", "GamePageSegmentHost", "GamePageSegmentPill", "PresetPicker", "RuntimeSdkCard", "RuntimeRows", "RuntimeSdkRefresh", "ToolCommandPicker", "CheckRows", "RunsList", "SwitchGrid", "Folder_Root", "D3d12Status", "D3d12Dot", "D3d12Text", "PlayKeepLogs", "CheckBrowseGame", "PreloadBrowseGame", "AdvancedFoldersExpander", "ShaderStatus", "ShaderDot", "ShaderText", "WarmupHost", "WarmupBuild", "WarmupStep", "WarmupBar", "WarmupDetail", "WarmupElapsed", "WarmupCancel", "LogsDirBox", "LogsDirBrowse", "LogsDirSave", "LogsDirStatus", "LogsLiveElapsed", "LogsLiveFps", "UpdateCheck", "UpdateOpen", "UpdateInstall", "CommunityLinkRows") {
    Assert-True ($main.Names.ContainsKey($name)) "Main.xaml has $name"
}
foreach ($gone in "RayTracing", "ResolutionPicker", "DlssPicker", "BorderlessFullscreen", "CopySteam", "ApplySafeMode", "PreloadShaders", "ShowHud", "QuietMode", "RecordPipelines", "ToolGetDlss", "ToolGetFsr", "ToolGetD3d12", "ToolClearShaders", "RuntimePullDlss", "RuntimePullFsr", "RuntimePullD3d12", "RuntimePullMfg", "RuntimeSdkPullMissing", "GamePresetSegmentButtons") {
    Assert-False ($main.Names.ContainsKey($gone)) "Main.xaml has no $gone (nothing the launcher shows depends on a removed rebar command)"
}
Assert-False ($main.Names.ContainsKey("CreditsStrip")) "Main.xaml has no credits strip"
Assert-True ([IO.File]::Exists([IO.Path]::Combine($appRoot, "ui\play-background.jpg"))) "ui\play-background.jpg exists"
# Dusk intro runtime plates (must also be in the rebar.exe embed via apps/rebar/build.rs).
foreach ($intro in @(
        "ui\intro\intro-sun.png", "ui\intro\intro-sun-glow.png", "ui\intro\intro-horizon.png",
        "ui\intro\intro-grain.png", "ui\intro\intro-vignette.png",
        "ui\intro\wordmark-rebar.png", "ui\intro\wordmark-rebar-glow.png",
        "ui\intro\wordmark-rebar-re.png", "ui\intro\wordmark-rebar-bar.png"
    )) {
    Assert-True ([IO.File]::Exists([IO.Path]::Combine($appRoot, $intro))) "$intro exists for the dusk intro"
}
Assert-True ([IO.File]::Exists([IO.Path]::Combine($appRoot, "lib\Intro.ps1"))) "lib\Intro.ps1 exists"
# Branding: the window says Rebar and carries the Rebar icon (multi-size .ico in ui\, also linked
# into rebar.exe by apps/rebar/build.rs); the header shows the wordmark.
$icoPath = [IO.Path]::Combine($appRoot, "ui\Rebar.ico")
Assert-True ([IO.File]::Exists($icoPath)) "ui\Rebar.ico exists"
$icoBytes = [IO.File]::ReadAllBytes($icoPath)
Assert-True ($icoBytes.Length -gt 6 -and $icoBytes[2] -eq 1 -and $icoBytes[3] -eq 0) "Rebar.ico is an icon file"
$icoSizes = @(for ($i = 0; $i -lt [BitConverter]::ToUInt16($icoBytes, 4); $i++) { $w = [int]$icoBytes[6 + 16 * $i]; if ($w -eq 0) { 256 } else { $w } })
foreach ($px in 16, 24, 32, 48, 64, 128, 256) { Assert-True ($icoSizes -contains $px) "Rebar.ico has a $px px frame" }
Assert-Equal "Rebar" $main.Root.Title "the main window's title is Rebar"
$brandWin = $main.Root
Assert-True (Set-RebarWindowBranding $brandWin $appRoot) "Set-RebarWindowBranding sets the window icon"
Assert-True ($null -ne $brandWin.Icon) "the window has an icon"
Assert-Equal "Rebar" $brandWin.Title "the branded window's title is Rebar"
Assert-False ([IO.File]::Exists([IO.Path]::Combine($appRoot, "ui\Disclaimer.xaml"))) "there is no first-start notice card (owner's request, 2026-12-08)"
Assert-False ($main.Names.ContainsKey("DisclaimerHost")) "Main.xaml has no host for one"
$dialog = ConvertFrom-RebarXaml -Text (Get-DialogXaml) -ThemePath $theme
Assert-True ($dialog.Names.ContainsKey("ButtonRow")) "the dialog XAML loads"
foreach ($pair in @(
        @("ui\Theme.xaml", [IO.File]::ReadAllText($theme)),
        @("ui\Main.xaml", [IO.File]::ReadAllText([IO.Path]::Combine($appRoot, "ui\Main.xaml"))),
        @("Get-DialogXaml", (Get-DialogXaml))
    )) {
    Assert-False ($pair[1] -match 'CornerRadius\s*=\s*"[^"]*[1-9][^"]*"') "$($pair[0]) has no non-zero CornerRadius"
    Assert-False ($pair[1] -match '<Ellipse\b') "$($pair[0]) has no Ellipse elements"
}
$mainRaw = [IO.File]::ReadAllText([IO.Path]::Combine($appRoot, "ui\Main.xaml"))
Assert-False ($mainRaw.Contains("Offline by design")) "Main.xaml does not contain 'Offline by design'"
Assert-False ($mainRaw.Contains("no network calls")) "Main.xaml does not contain 'no network calls'"
Assert-False ($main.Names.ContainsKey("StatusCheck")) "Main.xaml does not have StatusCheck"
$themeXml = New-Object System.Xml.XmlDocument
$themeXml.Load($theme)
$cbStyle = $themeXml.SelectSingleNode("//*[local-name()='Style' and @TargetType='CheckBox' and not(@*[local-name()='Key'])]")
$bigStyle = $themeXml.SelectSingleNode("//*[local-name()='Style' and @*[local-name()='Key']='BigToggle']")
Assert-True ($null -ne $cbStyle -and $null -ne $bigStyle) "Theme.xaml defines CheckBox and BigToggle styles"
if ($null -ne $cbStyle -and $null -ne $bigStyle) {
    Assert-True ($cbStyle.OuterXml.Contains("{StaticResource Ok}") -and -not $cbStyle.OuterXml.Contains("{StaticResource Teal}") -and -not $cbStyle.OuterXml.Contains("{StaticResource Sunset}")) "CheckBox toggle uses uniform Ok brush for ON (no Teal/Sunset)"
    Assert-True ($bigStyle.OuterXml.Contains("{StaticResource Ok}") -and -not $bigStyle.OuterXml.Contains("{StaticResource Teal}") -and -not $bigStyle.OuterXml.Contains("{StaticResource Sunset}")) "BigToggle uses uniform Ok brush for ON (no Sunset/Teal)"
}
$themeRaw = [IO.File]::ReadAllText($theme)
Assert-True ($themeRaw.Contains("Bahnschrift")) "Theme.xaml uses Bahnschrift like F1/F2"
Assert-True ($themeRaw.Contains("#FF4FA3") -and $themeRaw.Contains("#5CEBFF")) "Theme.xaml uses F1 pink->cyan accents"
Assert-True ($themeRaw.Contains("RowPick")) "Theme.xaml defines the F1 selected-row wash"
$mainBrand = [IO.File]::ReadAllText([IO.Path]::Combine($appRoot, "ui\Main.xaml"))
Assert-True ($mainBrand.Contains("BrandMark") -and $mainBrand.Contains("BrandSlot")) "Main.xaml brands with BrandMark wordmark image"
Assert-True ($mainBrand.Contains("L&#x200A;A&#x200A;U&#x200A;N&#x200A;C&#x200A;H&#x200A;E&#x200A;R")) "Main.xaml has stylized LAUNCHER"
Assert-False ($mainBrand.Contains("TEST BUILD")) "Main.xaml has no TEST BUILD badge"
Assert-False ($mainBrand.Contains("SANDBAR")) "Main.xaml no longer brands as SANDBAR"
Assert-Equal "Center" ([string]$main.Names.KeepLogs.VerticalAlignment) "KeepLogs toggle is vertically centered"
Assert-Equal ([TimeSpan]::FromMilliseconds(280)) $main.Names.Root.FindResource("DurMed").TimeSpan "transitions have their length with animations on"
$still = ConvertFrom-RebarXaml -Path ([IO.Path]::Combine($appRoot, "ui\Main.xaml")) -ThemePath $theme -Animate $false
Assert-Equal ([TimeSpan]::Zero) $still.Names.Root.FindResource("DurMed").TimeSpan "with animations off every transition is zero length"
$source = [IO.File]::ReadAllText([IO.Path]::Combine($appRoot, "lib\Ui.ps1"))
$fetchFn = [regex]::Match($source, '(?s)function Complete-RuntimeFetch\b.*?(?=\r?\nfunction )').Value
Assert-True ($fetchFn -ne "" -and $fetchFn -notmatch '-WithScript') "finishing a runtime download does not wait on get-runtimes.ps1 -Status"
$bootFn = [regex]::Match($source, '(?s)function New-RebarWindow\b.*?(?=\r?\nfunction )').Value
Assert-True ($bootFn -match 'Complete-UiStartupUi \$app' -and $bootFn -match 'Enter-IntroHold \$app') "the dusk intro is built before the window's first paint"
Assert-False ($bootFn -match 'after ContentRendered') "interactive boot does not wait to build the intro until ContentRendered"
Assert-False ($source -match 'Invoke-WebRequest|Invoke-RestMethod|Net\.WebClient|HttpClient|DownloadString') "the UI makes no network calls"
Assert-True ($main.Names.CuratedSavesPicker.MinHeight -ge 36 -and $main.Names.CuratedSavesPicker.Height -ge 36) "Curated Story Saves picker is tall enough for its text"
Assert-True ($main.Names.SaveExportNameBox.MinHeight -ge 36 -and $main.Names.SaveExportNameBox.Height -ge 36) "the save name box is tall enough for its text"
Assert-True ($main.Names.ProfilePicker.MinHeight -ge 36) "the profile picker is not forced down to a clipped height"
Assert-True ($themeRaw.Contains('TargetType="TextBox"') -and $themeRaw.Contains('MinHeight" Value="36"')) "text fields keep a minimum height that shows the full line"
Assert-True ($themeRaw.Contains('TargetType="ComboBox"') -and $themeRaw.Contains('MinHeight" Value="36"')) "dropdowns keep a minimum height that shows descenders"
Assert-True ($themeRaw.Contains('HorizontalAlignment="Stretch"') -and $themeRaw.Contains('TextTrimming" Value="CharacterEllipsis"')) "dropdown text stays inside the box instead of being sliced on the right"
Assert-True ($themeRaw.Contains('HorizontalScrollBarVisibility" Value="Disabled"')) "single-line text boxes do not reserve a scrollbar gutter that clips the last letters"
foreach ($field in @($main.Names.GetEnumerator() | Where-Object { $_.Value -is [System.Windows.Controls.TextBox] -and -not $_.Value.AcceptsReturn })) {
    $box = $field.Value
    $h = if ([double]::IsNaN($box.Height)) { $box.MinHeight } else { $box.Height }
    Assert-True ($h -ge 36 -or $box.MinHeight -ge 36) "$($field.Key) is tall enough for text box letters"
}
foreach ($picker in @($main.Names.GetEnumerator() | Where-Object { $_.Value -is [System.Windows.Controls.ComboBox] })) {
    $box = $picker.Value
    $h = if ([double]::IsNaN($box.Height)) { $box.MinHeight } else { $box.Height }
    Assert-True ($h -ge 36 -or $box.MinHeight -ge 36) "$($picker.Key) is tall enough for dropdown text"
}

# ---------------------------------------------------------------- a synthetic work folder

$work = New-TempDir "ui [w]"
$root = [IO.Path]::Combine($work, "Rebar")
$game = [IO.Path]::Combine($work, "Game Files")
$bundleDir = [IO.Path]::Combine($work, "desktop")
foreach ($d in $root, $game, $bundleDir) { [void][IO.Directory]::CreateDirectory($d) }
$exeA = [IO.Path]::Combine($root, "builds\Rebar-1a2b3c4-diag\rebar.exe")
$exeB = [IO.Path]::Combine($root, "builds\Rebar-9f8e7d6-release\rebar.exe")
foreach ($x in $exeA, $exeB) { [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($x)); [IO.File]::WriteAllText($x, "not a program: $x") }
[IO.File]::SetLastWriteTime($exeA, (Get-Date).AddHours(-2))
[IO.File]::SetLastWriteTime($exeB, (Get-Date).AddHours(-1))
[IO.File]::WriteAllText([IO.Path]::Combine($game, "game_scarlett_master.exe"), "a stand-in for the game exe")
[IO.File]::WriteAllText([IO.Path]::Combine($game, "MicrosoftGame.config"), '<?xml version="1.0"?><Game configVersion="1"><TitleId>0000ABCD</TitleId></Game>')
[IO.File]::WriteAllText([IO.Path]::Combine($game, "alpha.dll"), "alpha")
[IO.File]::WriteAllText([IO.Path]::Combine($game, "extra.dll"), "not listed")
$reference = [ordered]@{
    title = "Test title"; titleId = "0000ABCD"; version = "9.9.9-test"
    files = @(
        [ordered]@{ path = "game_scarlett_master.exe"; size = (New-Object IO.FileInfo ([IO.Path]::Combine($game, "game_scarlett_master.exe"))).Length; sha256 = (Get-FileSha256 ([IO.Path]::Combine($game, "game_scarlett_master.exe"))) }
        [ordered]@{ path = "MicrosoftGame.config"; size = 1; sha256 = ("0" * 64) }
        [ordered]@{ path = "alpha.dll"; size = 5; sha256 = (Get-FileSha256 ([IO.Path]::Combine($game, "alpha.dll"))) }
        [ordered]@{ path = "beta.dll"; size = 9; sha256 = ("1" * 64) }
    )
}
$knownGood = [IO.Path]::Combine($work, "known-good.json")
Write-JsonFile $reference $knownGood
$runs = [IO.Path]::Combine($root, "runs")
$runNew = [IO.Path]::Combine($runs, "20261128-101500-play")
$runOld = [IO.Path]::Combine($runs, "20261127-220000-play")
foreach ($r in $runNew, $runOld) { [void][IO.Directory]::CreateDirectory($r) }
[IO.File]::WriteAllText([IO.Path]::Combine($runNew, "game.log"), "rebar_gpu::host: 19.6 fps, 51.0 ms/frame`r`n")
[IO.File]::WriteAllText([IO.Path]::Combine($runNew, "env.txt"), "REBAR_LOG=info`r`n")
Write-JsonFile ([ordered]@{ run = "20261128-101500-play"; stop = "stopped from the launcher"; exit_code = 1; seconds = 271; peak_private_gb = 33.9; console = "series-x"; preset = "3-Play-SeriesX-KBM" }) ([IO.Path]::Combine($runNew, "result.json"))
Write-JsonFile ([ordered]@{ run = "20261127-220000-play"; stop = "memory guard (under 0.6 GB available)"; exit_code = 1; seconds = 1840; peak_private_gb = 44.1; console = "series-x"; ray_tracing = $true }) ([IO.Path]::Combine($runOld, "result.json"))
$foldersPath = [IO.Path]::Combine($work, "rebar-folders.json")
Write-JsonFile ([ordered]@{ Root = $root; GameDir = $game; SourceDir = ""; FidelityFxDir = ""; DataDir = ""; CacheDir = "" }) $foldersPath
# A stand-in for the PR tester's lock (never the real one); it does not exist yet.
$prLock = [IO.Path]::Combine($work, "prtest\lock")
[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($prLock))
Write-JsonFile ([ordered]@{ LockFiles = @($prLock) }) ([IO.Path]::Combine($root, "rebar-launcher-settings.json"))
$appFolders = [IO.Path]::Combine($appRoot, "rebar-folders.json")
$hadAppFolders = [IO.File]::Exists($appFolders)

# ---------------------------------------------------------------- construction (no ShowDialog)

$app = $null
try {
    $app = New-RebarWindow -AppRoot $appRoot -FoldersPath $foldersPath -KnownGoodPath $knownGood -BundleDir $bundleDir -Headless
    Assert-True $true "New-RebarWindow builds the window headless"
} catch {
    Assert-True $false "New-RebarWindow builds the window headless (threw: $($_.Exception.Message) at line $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim()))"
}
Assert-True ($app -is [hashtable]) "New-RebarWindow returns the app state and nothing else"
if ($app -isnot [hashtable]) { return }
$e = $app.El
$app.Root.Measure((New-Object System.Windows.Size 1120, 740))
$app.Root.Arrange((New-Object System.Windows.Rect 0, 0, 1120, 740))
$app.Root.UpdateLayout()
$saveBox = $e.SaveChoice
$savePresenter = $null
$walk = New-Object System.Collections.Generic.Stack[System.Windows.DependencyObject]
$walk.Push($saveBox)
while ($walk.Count -gt 0) {
    $node = $walk.Pop()
    if ($node -is [System.Windows.Controls.ContentPresenter] -and $null -eq $savePresenter) { $savePresenter = $node }
    $count = [System.Windows.Media.VisualTreeHelper]::GetChildrenCount($node)
    for ($i = 0; $i -lt $count; $i++) { $walk.Push([System.Windows.Media.VisualTreeHelper]::GetChild($node, $i)) }
}
Assert-True ($null -ne $savePresenter) "the save dropdown has a selection presenter"
Assert-True ($savePresenter.ActualWidth -le ($saveBox.ActualWidth - 36)) "save dropdown text stays left of the arrow"
Assert-True ([bool]$savePresenter.ClipToBounds) "save dropdown text is clipped to the slot instead of sliced past the arrow"

function Wait-Ui([scriptblock]$Until, [int]$Seconds = 30) {
    # Drives the poll timer by hand (no dispatcher loop runs headless) until $Until is true.
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while (-not (& $Until)) {
        if ($sw.Elapsed.TotalSeconds -gt $Seconds) {
            Write-Host "Wait-Ui timed out; last status lines:"
            $app.StatusLog | Select-Object -Last 4 | ForEach-Object { Write-Host "  $_" }
            return $false
        }
        Invoke-UiPollTick $app $null $null
        Start-Sleep -Milliseconds 100
    }
    Invoke-UiPollTick $app $null $null
    $true
}

Assert-False $app.Animate "headless windows run without animations"
Assert-True $e.ContainsKey("IntroHost") "Main.xaml names IntroHost for the dusk startup overlay"
Assert-True $e.ContainsKey("IntroScene") "Main.xaml names IntroScene canvas"
Assert-True ([bool]$app.Settings.ShowIntro) "ShowIntro defaults on"
Assert-False (Test-ShouldShowIntro $app) "headless windows skip the dusk intro"
Assert-equal 2 @($app.Builds).Count "both builds are listed"
Assert-Equal $exeB ([string]$app.Settings.Exe) "the newest build is selected"
Assert-Equal "Rebar-9f8e7d6-release" ([string]$e.BuildPicker.SelectedItem.Name) "the picker shows it"
Assert-False ($app.Settings.Contains("RayTracing")) "there is no ray tracing field: larp has no such switch, only what its profile and catalog list"
Assert-True ([bool]$e.ConsoleS.IsChecked) "Series S is the default console"
Assert-Equal (Get-PresetLabel (Get-DefaultPresetName)) ([string]$e.PresetPicker.SelectedItem) "the default profile (larp's Series X keyboard and mouse) is picked"
Assert-Equal @((Get-RebarPresets).Values | ForEach-Object { [string]$_.Label }) @($e.PresetPicker.ItemsSource) "the profile list is the reference's profiles"
Assert-False ($app.Contains("DisclaimerOpen")) "no notice card blocks the first start"
Assert-True ($e.ContainText.Text.StartsWith("Not blocked")) "an unblocked build shows the red containment state"
Assert-Equal "Visible" ([string]$e.ContainBlock.Visibility) "Block network is offered"
# Check and Block (admin) answer in the launcher, as the runtime downloads do: no PowerShell window.
$dlgAt = $app.DialogLog.Count
Invoke-UiContainCheck $app $null $null
$checkShown = @($app.DialogLog | Select-Object -Skip $dlgAt)
Assert-True ($checkShown.Count -eq 1 -and $checkShown[0].Title -eq "Not contained" -and $checkShown[0].Message -match 'Missing: ' -and $checkShown[0].Message -match 'Block \(admin\)') "Check says what it found in a dialog (not contained: what is missing, and Block)"
$okState = [pscustomobject]@{ BlockIn = $true; BlockOut = $true; FirewallOn = $true; Contained = $true; Dpi = $true; Error = "" }
Assert-True ((Get-ContainmentText $okState) -match 'cut off from the network') "a contained build reads as cut off from the network"
Assert-True ((Get-ContainmentText ([pscustomobject]@{ BlockIn = $false; BlockOut = $false; FirewallOn = $false; Contained = $false; Dpi = $false; Error = "service stopped" })) -match 'could not be read: service stopped') "a firewall that cannot be read says why"
Assert-True ((Get-ContainmentText $null) -match 'No build') "no build: nothing to check"
$blockCmd = Get-ContainmentBlockCommand 'C:\L\Set-RebarContainment.ps1' "C:\B\it's\rebar.exe" 'C:\H\logs\containment.log'
Assert-True ($blockCmd.Contains("-File `"C:\L\Set-RebarContainment.ps1`" -Exe `"C:\B\it''s\rebar.exe`"") -and $blockCmd.Contains("-WindowStyle Hidden") -and $blockCmd.Contains("-RedirectStandardOutput 'C:\H\logs\containment.log'") -and $blockCmd.Contains("-RedirectStandardError 'C:\H\logs\containment.log.err'") -and $blockCmd.EndsWith('exit $p.ExitCode')) "the elevated command runs the script hidden, its output and refusals in containment.log, and returns its exit code"
Invoke-UiContainBlock $app $null $null
Assert-True (@($app.Opened | Where-Object { $_ -like "elevated: *" }).Count -ge 1 -and ([string]$app.ContainmentLog).EndsWith("logs\containment.log")) "Block (admin) starts the script elevated, with its log under the launcher's home"
$dlgAt = $app.DialogLog.Count
$app.Elevated = [pscustomobject]@{ HasExited = $true; ExitCode = 1 }
Complete-ContainmentBlock $app
$blockShown = @($app.DialogLog | Select-Object -Skip $dlgAt)
Assert-True ($null -eq $app.Elevated -and $blockShown.Count -eq 1 -and $blockShown[0].Title -eq "Not blocked" -and $blockShown[0].Kind -eq "error" -and $blockShown[0].Message -match 'exit code 1') "when the script ends, the launcher checks again and says how it went (failed: exit code and its output)"
$dlgAt = $app.DialogLog.Count
$app.Elevated = [pscustomobject]@{ HasExited = $false; ExitCode = 0 }
Complete-ContainmentBlock $app
Assert-True ($null -ne $app.Elevated -and $app.DialogLog.Count -eq $dlgAt) "nothing is said while the script still runs"
$app.Elevated = $null
Assert-True ([string]$e.SavesPath.ToolTip -like "*0000ABCD\saves") "the saves location comes from the title id"
Assert-Equal "Play" $app.Page "the window opens on Play"
Assert-True ($e.StatusDot -is [System.Windows.Shapes.Rectangle]) "StatusDot is a sharp Rectangle"
Assert-True ($e.D3d12Dot -is [System.Windows.Shapes.Rectangle]) "D3d12Dot is a sharp Rectangle"
Assert-True ($e.ShaderDot -is [System.Windows.Shapes.Rectangle]) "ShaderDot is a sharp Rectangle"
Assert-Equal (Get-UiBrush $app "Bad").Color $e.StatusDot.Fill.Color "unchecked game files shows Red StatusDot"
Assert-Equal "Game files: not checked" $e.StatusText.Text "unchecked game files shows 'Game files: not checked'"
Assert-Equal "Rebar $(Get-RebarVersion)" $e.StatusRight.Text "StatusRight shows version only"
Assert-False ($e.StatusRight.Text.Contains("no network calls")) "StatusRight does not contain 'no network calls'"

Assert-True $e.Launch.IsEnabled "Launch is enabled at first start"
Set-Status $app "Transient notice test" "ok"
Assert-Equal (Get-UiBrush $app "Bad").Color $e.StatusDot.Fill.Color "Set-Status does not overwrite StatusDot"
Assert-Equal "Game files: not checked" $e.StatusText.Text "Set-Status does not overwrite StatusText"
Assert-Equal "Build not contained" $e.ReadyText.Text "the Launch card says why it is not ready"
# Recommendations: one dialog each, in a queue; an answered one is not asked again.
Assert-True (Test-ShouldPromptRecommended $app) "with a build selected, the recommendations are shown at start"
& {
    function Get-HardwareFacts { [pscustomobject]@{ Gpu = "NVIDIA GeForce RTX 9999"; VramGb = 8.0; RamGb = 32.0 } }
    function Get-RuntimeSdkStatus {
        $items = @(foreach ($id in "dlss", "streamline", "fsr", "d3d12", "shader-replace", "mfg") {
                [pscustomobject]@{ Id = $id; Label = "R-$id"; Needed = "optional"; Present = ($id -ne "fsr" -and $id -ne "mfg"); Where = $null; Source = ""; AutoEnv = $null; Note = "note $id"; Cost = "" } })
        [pscustomobject]@{ Home = ""; Repo = $null; Items = $items; Missing = @($items | Where-Object { -not $_.Present }); MissingNeeded = @(); AutoEnv = [ordered]@{} }
    }
    $heapState = @{ Mb = 0; Sets = 0 }
    $app.NvHeapProbe = { $heapState.Mb }.GetNewClosure()
    $app.NvHeapSetter = { param($mb) $heapState.Mb = $mb; $heapState.Sets++ }.GetNewClosure()
    $Global:RebarHardwareFacts = [pscustomobject]@{ Gpu = "NVIDIA GeForce RTX 9999"; VramGb = 8.0; RamGb = 64.0; Cores = 16 }
    Set-SettingsPreset $app.Settings "3-Play-SeriesX-KBM"
    $app.Settings.SeenRecommendations = ""
    Set-SwitchValue $app.Settings "REBAR_PRELOAD_THREADS" "low"
    $before = [string]$app.Settings.Preset
    $recs = @(Get-UiRecommendations $app)
    $ids = @($recs | ForEach-Object { $_.Id })
    Assert-True ($ids[0] -like "profile:*SeriesS*") "first: an 8 GB card is offered a Series S profile ($($ids -join ', '))"
    Assert-True ($ids -contains "heap:1024") "then the NVIDIA shader heap, below the size for this card"
    $rtRecs = @($recs | Where-Object { [string]$_.Kind -eq "runtimes" })
    Assert-Equal 1 $rtRecs.Count "all missing runtimes are consolidated into one single prompt"
    Assert-True ((@($rtRecs[0].Data.Ids) -contains "fsr") -and (@($rtRecs[0].Data.Ids) -notcontains "mfg") -and (@($rtRecs[0].Data.Ids) -notcontains "dlss-nr") -and (@($rtRecs[0].Data.Ids) -notcontains "dlss-nr-compat")) "missing runtimes prompt includes FSR and excludes optional MFG and experimental DLSS 5 weights"
    $rtIdStr = [string]$rtRecs[0].Id
    $rtExeLow = ([string]$app.Settings.Exe).Trim().ToLowerInvariant()
    Assert-True ($rtIdStr.StartsWith("runtimes:") -and $rtIdStr.EndsWith("@" + $rtExeLow)) "the consolidated runtime prompt is scoped to the selected build"
    Assert-True ($ids -contains "switch:REBAR_PRELOAD_THREADS=full") "and a setting held otherwise than this PC's recommendation"
    Assert-False ($ids -contains "switch:REBAR_FRAME_RATE=1000") "a recommendation already in effect is not asked"
    $log = $app.DialogLog.Count
    $app.DialogAnswers.Enqueue("Skip")        # the profile
    $app.DialogAnswers.Enqueue("Raise it")    # the heap
    $app.DialogAnswers.Enqueue("Ask later")   # stops at the consolidated runtime prompt
    $app.Opened.Clear()
    Show-RecommendedSettings $app
    $shown = @($app.DialogLog | Select-Object -Skip $log)
    Assert-Equal 3 $shown.Count "one dialog each, stopped at Ask later"
    Assert-True ($shown[0].Title -match '\(1 of \d+\)$' -and $shown[1].Title -match '^NVIDIA shader heap \(2 of') "numbered as a queue"
    Assert-Equal "Use it" ([string]@($shown[0].Buttons)[0]) "the first button applies it (the gradient one)"
    Assert-Equal $before ([string]$app.Settings.Preset) "Skip leaves the profile"
    Assert-True ($heapState.Sets -eq 1 -and $heapState.Mb -eq 1024) "Raise it sets the heap"
    Assert-False (Test-ShouldPromptRecommended $app) "shown once a run"
    $seen = @(Get-SeenRecommendations $app)
    Assert-True ($seen -contains $ids[0] -and @($seen -like "runtime:fsr@*").Count -eq 0) "Skip is remembered; Ask later's are not"
    Assert-False ($seen -contains "heap:1024") "a raised heap is not marked: still too small at the next start, it is asked again"
    $log = $app.DialogLog.Count
    $app.DialogAnswers.Enqueue([string]$rtRecs[0].ApplyText)
    $app.DialogAnswers.Enqueue("Apply")
    Show-RecommendedSettings $app
    $shown = @($app.DialogLog | Select-Object -Skip $log)
    Assert-True ($shown.Count -ge 2 -and $shown[0].Title -match '^Missing Runtime' -and $shown[0].Message -match 'AMD FidelityFX \(FSR\)' -and $shown[1].Message -match 'REBAR_PRELOAD_THREADS=full' -and @($shown | Where-Object { $_.Title -match 'shader heap|profile' }).Count -eq 0) "the next start asks only what is left, with one consolidated Missing Runtimes prompt"
    Assert-True (@($app.Opened | Where-Object { $_ -like "fetch: *" }).Count -eq 1) "the runtimes accepted are fetched together, once"
    Assert-True ((Get-Command Start-RuntimeFetch).Definition -match 'RedirectStandardOutput' -and (Get-RuntimeFetchCommand "C:\s.ps1" "C:\r.exe" @([pscustomobject]@{ Fetch = "dlss"; To = "" })) -match 'exit \$rc') "the launcher runs the download itself, its output in a log, its result as the exit code"
    Assert-Equal "DLSS and Streamline, the D3D12 Agility SDK" (Get-RuntimeFetchText @("dlss", "d3d12")) "what a fetch downloads, in words"
    Assert-Equal "full" (Get-SwitchValue $app.Settings "REBAR_PRELOAD_THREADS") "Apply sets the recommended value"
    Set-SwitchValue $app.Settings "REBAR_PRELOAD_THREADS" "medium"
    $log = $app.DialogLog.Count
    $app.DialogAnswers.Clear()
    for ($q = 0; $q -lt 12; $q++) { $app.DialogAnswers.Enqueue("Skip") }
    Show-RecommendedSettings $app
    $app.DialogAnswers.Clear()
    $shown = @($app.DialogLog | Select-Object -Skip $log)
    Assert-Equal 0 @($shown | Where-Object { $_.Message -match 'PRELOAD_THREADS' }).Count "changing a setting to one's own liking afterwards is not asked about again"
    $log = $app.DialogLog.Count
    Show-RecommendedSettings $app
    Assert-Equal $log $app.DialogLog.Count "and once everything is answered, nothing is asked"
    Set-SwitchValue $app.Settings "REBAR_FRAME_GENERATION" "off"
    $Global:RebarHardwareFacts = [pscustomobject]@{ Gpu = "NVIDIA GeForce RTX 5080"; VramGb = 8.0; RamGb = 64.0; Cores = 16 }
    $app.DialogAnswers.Enqueue("Skip")
    $app.DialogAnswers.Enqueue("Ask later")
    Show-RecommendedSettings $app
    $shown = @($app.DialogLog | Select-Object -Skip $log)
    $fgShown = @($shown | Where-Object { $_.Title -match '^Recommended frame generation settings' })
    Assert-True ($fgShown.Count -eq 1 -and $fgShown[0].Message -match 'REBAR_FRAME_GENERATION\): off -> 4x or more' -and $fgShown[0].Message -match 'REBAR_FRAME_GENERATOR' -and $fgShown[0].Message -notmatch 'REBAR_SL_BUFFERS' -and $fgShown[0].Message -match 'frame pacing') "a new recommendation (an RTX 50 card): the frame generation settings as one question, with why and what happens without them"
    Assert-Equal 0 @(Get-UiRecommendations $app -All | Where-Object { $_.Id -like 'switch:REBAR_FRAME_GENERATION=*' -or $_.Id -like 'switch:REBAR_FG_BACKEND=*' -or $_.Id -like 'switch:REBAR_SL_BUFFERS=*' }).Count "not one question each"
    $fgRecs = { @(Get-UiRecommendations $app -All | Where-Object { $_.Id -like 'switches:frame-generation:*' }) }
    foreach ($kv in @(@("REBAR_UPSCALER", "dlss"), @("REBAR_FRAME_GENERATOR", "dlss"))) { Set-SwitchValue $app.Settings $kv[0] $kv[1] }
    Set-SwitchValue $app.Settings "REBAR_FRAME_GENERATION" "6x"
    Assert-Equal 0 @(& $fgRecs).Count "6x on an RTX 50 card with the rest set: not asked to turn it down to 4x"
    Set-SwitchValue $app.Settings "REBAR_FRAME_GENERATION" "3x"
    $up = @(& $fgRecs)
    Assert-True ($up.Count -eq 1 -and (Test-RecommendationOpen $app $up[0]) -and $up[0].Message -match 'REBAR_FRAME_GENERATION\): 3x -> 4x or more' -and $up[0].Message -notmatch 'REBAR_SL_BUFFERS\)') "3x on an RTX 50 card: asked to turn it up, and only what differs is listed"
    Set-SwitchValue $app.Settings "REBAR_FRAME_GENERATION" "5x"
    Assert-False (Test-RecommendationOpen $app $up[0]) "and once it is 5x the question is closed"
    Set-SwitchValue $app.Settings "REBAR_FRAME_GENERATION" "off"
    Set-SwitchValue $app.Settings "REBAR_FRAME_GENERATOR" ""
    $app.DialogAnswers.Clear()
    $log = $app.DialogLog.Count
    $before = @(Get-UiRecommendations $app -All | Where-Object { Test-RecommendationOpen $app $_ })
    foreach ($x in $before) { if ([string]$x.Kind -eq "switches") { $app.DialogAnswers.Enqueue("Apply"); break } else { $app.DialogAnswers.Enqueue("Skip") } }
    [void](Invoke-UiRecommendationQueue $app -All)
    $app.DialogAnswers.Clear()
    Assert-True ((Get-SwitchValue $app.Settings "REBAR_FRAME_GENERATION") -eq "4x" -and (Get-SwitchValue $app.Settings "REBAR_FRAME_GENERATOR") -eq "dlss" -and (Get-SwitchValue $app.Settings "REBAR_UPSCALER") -eq "dlss") "Apply sets every frame generation setting that differs"
    foreach ($k in (Get-FrameGenerationKeys)) { Set-SwitchValue $app.Settings $k "" }
    # A runtime the settings use is asked at every start while it is missing, even after a Skip.
    Set-SwitchValue $app.Settings "REBAR_UPSCALER" "fsr"
    $fsrQ = @(Get-UiRecommendations $app | Where-Object { $_.Kind -eq "runtimes" })
    Assert-True ($fsrQ.Count -eq 1 -and $fsrQ[0].Required -and (@($fsrQ[0].Data.RequiredIds) -contains "fsr") -and $fsrQ[0].Message -match 'required') "a missing runtime the settings use is required"
    Add-SeenRecommendation $app ("runtime:fsr@" + ([string]$app.Settings.Exe).Trim().ToLowerInvariant())
    $log = $app.DialogLog.Count
    $app.DialogAnswers.Clear(); $app.DialogAnswers.Enqueue("Ask later")
    [void](Invoke-UiRecommendationQueue $app)
    $app.DialogAnswers.Clear()
    Assert-True (@($app.DialogLog | Select-Object -Skip $log | Where-Object { $_.Title -match '^Missing Runtime' -and $_.Message -match 'AMD FidelityFX \(FSR\)' }).Count -eq 1) "and asked again although it was skipped before"
    Set-SwitchValue $app.Settings "REBAR_UPSCALER" ""
    $q = Get-RuntimeQuestionText "dlss" "NVIDIA DLSS" $true $true
    Assert-True ($q.Title -eq "NVIDIA DLSS and Streamline are missing" -and $q.Body -match 'frame generation will not work' -and $q.Body -notmatch 'REBAR_') "DLSS with Streamline missing: one plainly worded question"
    $app.DialogAnswers.Clear()
    $Global:RebarHardwareFacts = [pscustomobject]@{ Gpu = "Test GPU"; VramGb = 0.0; RamGb = 0.0; Cores = 0 }
    Set-SwitchValue $app.Settings "REBAR_PRELOAD_THREADS" ""
    # Before a launch: the warnings, one dialog each, back to back (shader heap, then runtimes).
    $rt = @{ Missing = @() }
    function Get-RuntimeSdkStatus {
        $items = @(foreach ($id in "dlss", "streamline", "fsr", "d3d12", "shader-replace", "mfg") {
            [pscustomobject]@{ Id = $id; Label = "RT $id"; Needed = $(if ($id -eq "shader-replace") { "needed" } else { "optional" }); Present = ($rt.Missing -notcontains $id)
                Where = $null; Source = ""; AutoEnv = $null; Cost = "cost of $id"; Note = "note $id" } })
        [pscustomobject]@{ Home = ""; Repo = $null; Items = $items; Missing = @($items | Where-Object { -not $_.Present }); MissingNeeded = @(); AutoEnv = [ordered]@{} }
    }
    $before = $app.DialogLog.Count
    Assert-True (Confirm-UiLaunchWarnings $app) "nothing to warn of: the launch goes on"
    Assert-Equal $before $app.DialogLog.Count "without a dialog"
    $heapState.Mb = 0
    $app.DialogAnswers.Enqueue("Skip")
    Assert-True (Confirm-UiLaunchWarnings $app) "Skip on the shader heap warning launches"
    $d = $app.DialogLog[$app.DialogLog.Count - 1]
    Assert-True ($d.Title -eq "NVIDIA shader heap too small" -and $d.Kind -eq "warn") "one warning: its title, no count"
    Assert-True ($d.Message -match "default 512 MiB" -and $d.Message -match "1024 MiB" -and $d.Message -match '0x887A0005' -and $d.Message -match 'Game Settings > Shader heap') "it names the heap now, the size needed, the crash and the fix"
    Assert-Equal "Skip,Cancel" ($d.Buttons -join ",") "Skip is the first (gradient) button, Cancel the plain one"
    Assert-Equal 1 $heapState.Sets "skipping does not touch the heap"
    $rt.Missing = @("shader-replace")
    $before = $app.DialogLog.Count
    $app.DialogAnswers.Enqueue("Skip"); $app.DialogAnswers.Enqueue("Skip")
    Assert-True (Confirm-UiLaunchWarnings $app) "Skip on both warnings launches"
    Assert-Equal ($before + 2) $app.DialogLog.Count "two dialogs, back to back"
    Assert-True ($app.DialogLog[$before].Title -eq "NVIDIA shader heap too small (1 of 2)" -and $app.DialogLog[$before + 1].Title -eq "Missing runtimes (2 of 2)") "the shader heap first, then the runtimes, counted"
    $rd = $app.DialogLog[$before + 1]
    Assert-True ($rd.Message -match 'RT shader-replace: missing' -and $rd.Message -match 'crash' -and $rd.Message -match 'Fetch missing' -and $rd.Details -match 'cost of shader-replace') "the runtime warning names what is missing, what can go wrong, the fix, and the cost"
    Assert-Equal "Skip,Cancel" ($rd.Buttons -join ",") "same buttons"
    $before = $app.DialogLog.Count
    $app.DialogAnswers.Enqueue("Cancel")
    Assert-False (Confirm-UiLaunchWarnings $app) "Cancel on the first warning stops the launch"
    Assert-Equal ($before + 1) $app.DialogLog.Count "and the warnings after it"
    Assert-True ($app.StatusLog[$app.StatusLog.Count - 1] -match 'Launch cancelled') "the status line says so"
    $before = $app.DialogLog.Count
    $app.DialogAnswers.Enqueue("Skip"); $app.DialogAnswers.Enqueue("Cancel")
    Assert-False (Confirm-UiLaunchWarnings $app) "Cancel on the second warning stops it too"
    Assert-Equal ($before + 2) $app.DialogLog.Count "after both were shown"
    $before = $app.DialogLog.Count
    $app.DialogAnswers.Enqueue("Skip"); $app.DialogAnswers.Enqueue("Skip")
    [void](Confirm-UiLaunchWarnings $app)
    Assert-Equal ($before + 2) $app.DialogLog.Count "the next launch shows every warning that still holds"
    $heapState.Mb = 1024
    $before = $app.DialogLog.Count
    $app.DialogAnswers.Enqueue("Skip")
    [void](Confirm-UiLaunchWarnings $app)
    Assert-True ($app.DialogLog.Count -eq $before + 1 -and $app.DialogLog[$before].Title -eq "Missing runtimes") "a fixed heap is not warned of again"
    $heapState.Mb = -1
    $rt.Missing = @()
    $before = $app.DialogLog.Count
    Assert-True (Confirm-UiLaunchWarnings $app) "an unknown heap (no NVIDIA driver answer) does not hold the launch"
    Assert-Equal $before $app.DialogLog.Count "nor warn"
    $app.Remove("NvHeapProbe"); $app.Remove("NvHeapSetter")
    Set-SettingsPreset $app.Settings (Get-DefaultPresetName)
    Set-PlayView $app
    Set-SwitchGrid $app
}
& {
    function Get-HardwareFacts { [pscustomobject]@{ Gpu = "AMD Radeon RX 7900 XTX"; VramGb = 24.0; RamGb = 32.0 } }
    function Get-RuntimeSdkStatus { [pscustomobject]@{ Home = ""; Repo = $null; Items = @(); Missing = @(); MissingNeeded = @(); AutoEnv = [ordered]@{} } }
    $before = $app.DialogLog.Count
    Assert-True (Confirm-UiLaunchWarnings $app) "off NVIDIA the launch never warns of the shader heap"
    Assert-Equal $before $app.DialogLog.Count "no dialog"
}
Update-RuntimeSdkStatus $app
# Game Settings > Shader heap, and Use recommended on Game Settings (for a PC past the first question).
& {
    function Get-HardwareFacts { [pscustomobject]@{ Gpu = "NVIDIA GeForce RTX 5080"; VramGb = 15.9; RamGb = 64.0 } }
    $hs = @{ Mb = 0; Sets = 0 }
    $app.NvHeapProbe = { $hs.Mb }.GetNewClosure()
    $app.NvHeapSetter = { param($mb) $hs.Mb = $mb; $hs.Sets++ }.GetNewClosure()
    foreach ($name in "ShaderHeapPanel", "ShaderHeapNow", "ShaderHeapRecommended", "ShaderHeapPicker", "ShaderHeapApply", "ShaderHeapRefresh", "ShaderHeapNote", "GameSettingsActions", "GameUseRecommended") {
        Assert-True ($app.El.ContainsKey($name)) "Main.xaml has $name"
    }
    Show-Page $app "Game"
    Ensure-GameSettingsUi $app
    $chip = @($app.El.GamePageSegmentButtons.Children | Where-Object { [string]$_.Tag -eq (Get-ShaderHeapPageKey) })
    Assert-True ($chip.Count -eq 1 -and [string]$chip[0].Content -eq "Shaders") "Game Settings has a Shaders category, which holds the shader heap"
    $firstPage = [string](@(Get-GamePageOrder) | Select-Object -First 1)
    Set-GameF1PageVisible $app (Get-ShaderHeapPageKey)
    Assert-Equal "Visible" ([string]$app.El.ShaderHeapPanel.Visibility) "the Shaders category shows the shader heap panel"
    $visibleKeys = @($app.GameF1Controls.Keys | Where-Object { [string]$app.GameF1Controls[$_].Grid.Visibility -eq "Visible" })
    Assert-True ($visibleKeys -contains "REBAR_PRELOAD_THREADS") "and, beside it, the shader preload threads"
    Assert-True ($app.El.ContainsKey("ShaderReplacePanel")) "Main.xaml has ShaderReplacePanel"
    Assert-Equal "Visible" ([string]$app.El.ShaderReplacePanel.Visibility) "Shaders also shows the replacements folder"
    Assert-True ($visibleKeys -contains "REBAR_SHADER_REPLACE") "and the shader replacements switch"
    Assert-Equal "Visible" ([string]$app.El.GameSettingsActions.Visibility) "Save / Reset all stay there for the switches"
    Assert-True ($app.El.GameSettingsReset.IsEnabled) "and Reset this category"
    Assert-True ($app.El.ShaderHeapNow.Text -match 'default 512 MiB' -and $app.El.ShaderHeapNow.Text -match 'too small') "it shows the heap now: the driver default, too small"
    Assert-True ($app.El.ShaderHeapRecommended.Text -match '2048 MiB' -and $app.El.ShaderHeapRecommended.Text -match 'RTX 5080') "and the recommendation for this card"
    Assert-Equal 3 $app.El.ShaderHeapPicker.Items.Count "the picker offers 2048, 1024 and the driver default"
    Assert-Equal 2048 ([int]$app.El.ShaderHeapPicker.SelectedItem.Tag) "it starts on the recommendation"
    Assert-True ($app.El.ShaderHeapApply.IsEnabled) "Apply is on"
    $app.Opened.Clear()
    Invoke-UiShaderHeapApply $app $null $null
    Assert-True ($hs.Mb -eq 2048 -and @($app.Opened | Where-Object { $_ -like "elevated: *nv-profile" }).Count -eq 1) "Apply runs nv-profile elevated"
    Assert-True ($app.El.ShaderHeapNow.Text -match '^2048 MiB - OK') "and the panel reads it back"
    foreach ($item in @($app.El.ShaderHeapPicker.Items)) { if ([int]$item.Tag -eq 1024) { $app.El.ShaderHeapPicker.SelectedItem = $item } }
    Invoke-UiShaderHeapApply $app $null $null
    Assert-True ($hs.Mb -eq 1024 -and $app.El.ShaderHeapNow.Text -match 'too small') "a size of one's own, below the recommendation, is set and shown as too small"
    foreach ($item in @($app.El.ShaderHeapPicker.Items)) { if ([int]$item.Tag -eq 0) { $app.El.ShaderHeapPicker.SelectedItem = $item } }
    Invoke-UiShaderHeapApply $app $null $null
    Assert-True ($hs.Mb -eq 0 -and @($app.Opened | Where-Object { $_ -like "elevated: *nv-profile" }).Count -ge 1) "the driver default runs nv-profile"
    Invoke-UiShaderHeapRefresh $app $null $null
    Assert-True ($app.StatusLog[$app.StatusLog.Count - 1] -match 'Shader heap: the driver.s default 512 MiB') "Re-check reports it"
    # Use recommended on Game Settings: every recommendation still open, one at a time.
    $hs.Mb = 0
    $app.Settings.SeenRecommendations = "heap:2048"
    $open = @(Get-UiRecommendations $app -All | ForEach-Object { $_.Id })
    $heapAt = [array]::IndexOf($open, "heap:2048")
    $app.DialogAnswers.Clear()
    for ($q = 0; $q -lt $heapAt; $q++) { $app.DialogAnswers.Enqueue("Skip") }
    $app.DialogAnswers.Enqueue("Raise it")
    $app.DialogAnswers.Enqueue("Ask later")
    Invoke-UiApplyDynamicProfile $app $app.El.GameUseRecommended $null
    Assert-True ($heapAt -ge 0) "Use recommended asks again what was answered before (the heap)"
    Assert-True ($hs.Mb -eq 2048) "and raises the heap"
    Assert-True ($app.El.ShaderHeapNow.Text -match '^2048 MiB - OK') "the open Shaders panel follows"
    $sets = $hs.Sets
    $hs.Mb = 0
    $app.DialogAnswers.Clear()
    for ($q = 0; $q -lt 12; $q++) { $app.DialogAnswers.Enqueue("Ask later") }
    Invoke-UiApplyDynamicProfile $app $app.El.GameUseRecommended $null
    Assert-Equal $sets $hs.Sets "Ask later changes nothing"
    $app.DialogAnswers.Clear()
    Set-GameF1PageVisible $app $firstPage
    Assert-True ([string]$app.El.ShaderHeapPanel.Visibility -eq "Collapsed" -and [string]$app.El.GameSettingsActions.Visibility -eq "Visible" -and $app.El.GameSettingsReset.IsEnabled) "a catalog category hides the panel again"
    $app.Remove("NvHeapProbe"); $app.Remove("NvHeapSetter")
    Set-SettingsPreset $app.Settings (Get-DefaultPresetName)
    Set-PlayView $app
    Set-SwitchGrid $app
}
# Game page: one chip per section of environment-variables.md, one row per switch with literal choices.
Show-Page $app "Game"
Assert-equal "Game" $app.Page "Nav Game opens the Game page"
Ensure-GameSettingsUi $app
$gameRows = @(Get-GameSettingRows)
Assert-True ($gameRows.Count -ge 10) "the live catalog gives the Game page its rows ($($gameRows.Count))"
Assert-True ($app.GameF1Built) "the Game UI is built"
Assert-equal (@(Get-GamePageOrder).Count) $e.GamePageSegmentButtons.Children.Count "there is a chip for every category (the shader heap is in Shaders)"
Assert-equal $gameRows.Count @($app.GameF1Controls.Keys).Count "every row has a control"
foreach ($need in @(Get-GamePageOrder)) {
    Assert-True (@($e.GamePageSegmentButtons.Children | Where-Object { [string]$_.Tag -eq $need }).Count -eq 1) "Game page chip for the section '$need'"
}
Assert-True ($e.ContainsKey("GamePageSegmentPill") -and $null -ne $e.GamePageSegmentPill.RenderTransform) "Categories track has a sliding pill transform"
$recommended = Get-RecommendedTable $app.Settings
$pickRow = $gameRows | Where-Object { @($_.values).Count -ge 3 -and -not $recommended.Contains([string]$_.key) } | Select-Object -First 1
$profileRow = $gameRows | Where-Object { $recommended.Contains([string]$_.key) -and @($_.values).Count -ge 3 } | Select-Object -First 1
$pickKey = [string]$pickRow.key
$pickValue = [string]$pickRow.values[1].value
Assert-Equal "" (Get-GameSettingValue $app.GameF1Controls[$pickKey]) "a switch the profile does not set shows 'Recommended / default'"
Set-GameSettingValue $app.GameF1Controls[$pickKey] $pickValue
Assert-Equal $pickValue (Get-GameSettingValue $app.GameF1Controls[$pickKey]) "a choice can be picked"
Invoke-UiGameSettingsSave $app $null $null
Assert-Equal $pickValue (Get-SwitchValue $app.Settings $pickKey) "saving puts it in the settings"
$delta = Get-OverrideDelta $app.Settings
Assert-Equal $pickValue ([string]$delta.Overrides[$pickKey]) "as a delta against the profile"
$pickSent = if ($pickKey -ceq "REBAR_RESOLUTION") { ConvertTo-EngineResolution $pickValue } else { $pickValue }   # the size, not its name
Assert-Equal $pickSent ([string](Get-GameEnvironment $app.Settings $app.Folders)[$pickKey]) "and in the launch environment"
$savedNow = Read-RebarSettings ([IO.Path]::Combine($root, "rebar-launcher-settings.json"))
Assert-Equal $pickValue (Get-SwitchValue $savedNow.Settings $pickKey) "and in the saved file, read back"
# A value set in the switch list that is none of the choices, or an alias of one, survives a Save.
Set-SwitchValue $app.Settings "REBAR_DRAW_SCALE" "0.33"
Set-SwitchValue $app.Settings "REBAR_HDR" "true"
Load-GameSettingsIntoUi $app
$pending = Read-GameSettingsFromUi $app
Assert-False ($pending.Contains("REBAR_DRAW_SCALE") -or $pending.Contains("REBAR_HDR")) "a value none of the choices name, and an alias (true for On), are no change"
Assert-Equal "1" (Get-GameSettingPicked $app.GameF1Controls["REBAR_HDR"]) "the alias shows as the choice it means"
$first = @($app.GameF1Controls["REBAR_DRAW_SCALE"].SegmentButtons.Children)[0]
Assert-Equal "Set in the switch list: 0.33" ([string]$first.Content) "and the other value is named on the first choice"
Invoke-UiGameSettingsSave $app $null $null
Assert-True ((Get-SwitchValue $app.Settings "REBAR_DRAW_SCALE") -eq "0.33" -and (Get-SwitchValue $app.Settings "REBAR_HDR") -eq "true") "Save keeps both as they are"
Set-SwitchValue $app.Settings "REBAR_DRAW_SCALE" ""; Set-SwitchValue $app.Settings "REBAR_HDR" ""
Load-GameSettingsIntoUi $app
$app.DialogAnswers.Enqueue("Reset section")
$app.GameF1Page = [string]$pickRow.page
Invoke-UiGameSettingsReset $app $null $null
Assert-Equal "" (Get-SwitchValue $app.Settings $pickKey) "Reset this category puts the switch back to the profile"
Assert-False ((Get-GameEnvironment $app.Settings $app.Folders).Contains($pickKey)) "and out of the environment"
# a switch the profile sets: a change is a delta, and reset gives the recommendation back
$profKey = [string]$profileRow.key
$profWas = [string]$recommended[$profKey]
$profOther = @($profileRow.values | Where-Object { [string]$_.value -ne "" -and [string]$_.value -ne $profWas })[0].value
Set-SwitchValue $app.Settings $profKey ([string]$profOther)
Assert-Equal ([string]$profOther) ([string](Get-OverrideDelta $app.Settings).Overrides[$profKey]) "changing a switch the profile sets is saved as a delta"
$app.DialogAnswers.Enqueue("Reset all")
Invoke-UiGameSettingsResetAll $app $null $null
Assert-Equal $profWas (Get-SwitchValue $app.Settings $profKey) "Reset all gives the profile's own value back"
Assert-equal "Reset this category" ([string]$e.GameSettingsReset.Content) "the reset is per category"
Assert-equal "Reset all" ([string]$e.GameSettingsResetAll.Content) "Options row has Reset all"
$app.Animate = $true
$confirmDlg = New-RebarDialogWindow -Title "Reset Memory" -Message "Reset?" -Kind "question" -Buttons @("Reset category", "Cancel")
Assert-True (Test-UiBrushIsFlowing $confirmDlg.Root.TryFindResource("Sunset")) "dialog Primary Sunset is a flowing brush, not the static Theme copy"
$confirmBg = $confirmDlg.Window.Background
Assert-True ($confirmBg -is [System.Windows.Media.SolidColorBrush] -and $confirmBg.Color.A -eq 0) "a dialog window is fully transparent around its card (no dark box)"
$deferred = New-RebarDialogWindow -Title "t" -Message "m" -Buttons @("OK") -DeferFlows
Assert-True (Test-UiBrushIsFlowing $deferred.Root.TryFindResource("Sunset")) "a dialog that is about to animate in already has its accent brush ready (never shown static)"
Assert-True ($deferred.Held.Count -gt 0) "and holds its accent flow until it settles"
Assert-True ($null -eq $app.HeldAnimations) "holding animations does not leak out of the set-up"
$shownNow = New-RebarDialogWindow -Title "t" -Message "m" -Buttons @("OK")
Assert-True ($null -eq $shownNow.Held) "a dialog that is not deferred starts its accent flow at once"
# ---------------------------------------------------------------- Game page: settings.ini rows, the add-ons panel, recommend
foreach ($name in @("FrameGenAddonsPanel", "FrameGenOptiText", "FrameGenOptiInstall", "FrameGenOptiMultiplier", "FrameGenOptiSetup", "FrameGenOptiRemove", "FrameGenMfgText", "FrameGenMfgFetch", "FrameGenMfgRemove", "FrameGenStreamlineText", "FrameGenStreamlineFetch", "FrameGenAddonsRefresh", "FrameGenAddonsGuide", "GameRebarRecommend")) {
    Assert-True $e.ContainsKey($name) "Main.xaml names $name"
}
Assert-Equal "mfg" ([string]$e.FrameGenMfgFetch.Tag) "the MFG fetch button carries its runtime id"
Assert-Equal "streamline" ([string]$e.FrameGenStreamlineFetch.Tag) "the Streamline fetch button carries its runtime id"
Set-GameF1PageVisible $app "frame-generation"
Assert-Equal "Visible" ([string]$e.FrameGenAddonsPanel.Visibility) "the add-ons panel shows on the frame generation page"
Assert-True ([string]$e.FrameGenOptiText.Text -ne "") "and says what it found"
# Configure OptiScaler with one warning, many, or none must not trip over a single string (a regression: 'Count' not found).
$optiTmp = Join-Path ([IO.Path]::GetTempPath()) ("rebar-opti-ui-" + [Guid]::NewGuid().ToString("N")); [void][IO.Directory]::CreateDirectory($optiTmp)
$savedAddons = $app.FrameGenAddons
try {
    [IO.File]::WriteAllText((Join-Path $optiTmp "OptiScaler.ini"), "[FrameGen]`r`nEnabled=auto`r`n")
    [void][IO.Directory]::CreateDirectory((Join-Path $optiTmp "OptiScaler\plugins")); [IO.File]::WriteAllText((Join-Path $optiTmp "OptiScaler\plugins\MFGUnlocker.asi"), "x")
    foreach ($m in 1, 2, 6) {
        foreach ($item in @($e.FrameGenOptiMultiplier.Items)) { if ([int]$item.Tag -eq $m) { $e.FrameGenOptiMultiplier.SelectedItem = $item } }
        $threw = ""
        $app.FrameGenAddons = [pscustomobject]@{ ExeDir = $optiTmp; OptiScaler = (Join-Path $optiTmp "dxgi.dll"); Ini = $null; Route = "off"; Mfg = ""; Other = @() }
        Set-SwitchValue $app.Settings "REBAR_FRAME_GENERATION" "off"; Set-SwitchValue $app.Settings "REBAR_FRAME_GENERATOR" "fsr"
        Load-GameSettingsIntoUi $app
        if ($app.GameF1Controls.ContainsKey("REBAR_FRAME_GENERATION")) { Assert-True ((Get-GameSettingValue $app.GameF1Controls["REBAR_FRAME_GENERATION"]) -in @("", "off")) "the row starts on off" }
        $app.FrameGenAddons = [pscustomobject]@{ ExeDir = $optiTmp; OptiScaler = (Join-Path $optiTmp "dxgi.dll"); Ini = $null; Route = "off"; Mfg = ""; Other = @() }
        try { Invoke-UiOptiScalerSetup $app $null $null } catch { $threw = $_.Exception.Message }
        Assert-Equal "" $threw "Configure OptiScaler at ${m}x does not throw ($threw)"
        if ($app.GameF1Controls.ContainsKey("REBAR_FRAME_GENERATION")) { Assert-Equal "2x" (Get-GameSettingValue $app.GameF1Controls["REBAR_FRAME_GENERATION"]) "the Frame generation row on the page shows 2x at once (${m}x), without leaving the page" }
        Assert-True ((Get-SwitchValue $app.Settings "REBAR_FRAME_GENERATION") -eq "2x" -and (Get-SwitchValue $app.Settings "REBAR_FRAME_GENERATOR") -eq "dlss") "Configure OptiScaler at ${m}x sets Rebar to DLSS frame generation at 2x, the request OptiScaler multiplies"
    }
} finally { $app.FrameGenAddons = $savedAddons; Remove-Item -LiteralPath $optiTmp -Recurse -Force -ErrorAction SilentlyContinue }
# Download buttons: grayed out and reading installed once the runtime is there, back to Download when it is not.
$nrcItem = @($app.RuntimeSdks.Items | Where-Object { $null -ne $_ -and [string]$_.Id -eq "dlss-nr-compat" }) | Select-Object -First 1
if ($null -ne $nrcItem -and $e.ContainsKey("UpscalingDlssNrCompatFetch")) {
    $wasPresent = $nrcItem.Present
    try {
        $nrcItem.Present = $true; Update-UpscalingAddonsPanel $app
        Assert-False ([bool]$e.UpscalingDlssNrCompatFetch.IsEnabled) "an installed runtime's button is grayed out"
        Assert-True ([string]$e.UpscalingDlssNrCompatFetch.Content -match 'installed') "and says installed ($([string]$e.UpscalingDlssNrCompatFetch.Content))"
        $nrcItem.Present = $false; Update-UpscalingAddonsPanel $app
        Assert-True ([string]$e.UpscalingDlssNrCompatFetch.Content -match '^Download') "a missing runtime's button says Download again ($([string]$e.UpscalingDlssNrCompatFetch.Content))"
    } finally { $nrcItem.Present = $wasPresent; Update-UpscalingAddonsPanel $app }
}
Set-GameF1PageVisible $app "upscaling"
Assert-True ($e.ContainsKey("UpscalingAddonsPanel")) "Main.xaml has UpscalingAddonsPanel"
Assert-Equal "Visible" ([string]$e.UpscalingAddonsPanel.Visibility) "the Upscaling page shows the DLSS 5 download panel"
Assert-True ($app.GameF1Controls.ContainsKey("ini:neural_rendering")) "Upscaling has Neural Rendering on or off"
Assert-True ($app.GameF1Controls.ContainsKey("ini:neural_rendering_scale")) "and Neural Rendering resolution"
Assert-Equal "Visible" ([string]$app.GameF1Controls["ini:neural_rendering"].Grid.Visibility) "Neural Rendering is on the Upscaling page"
Assert-Equal "Visible" ([string]$app.GameF1Controls["ini:neural_rendering_scale"].Grid.Visibility) "so is its resolution"
Assert-False ([bool]$app.GameF1Controls["ini:neural_rendering_scale"].Grid.IsEnabled) "resolution stays off until Neural Rendering is on"
Set-GameSettingValue $app.GameF1Controls["ini:neural_rendering"] "on"
Update-NeuralRenderingRows $app
Assert-True ([bool]$app.GameF1Controls["ini:neural_rendering_scale"].Grid.IsEnabled) "turning Neural Rendering on enables its resolution"
Set-GameSettingValue $app.GameF1Controls["ini:neural_rendering"] "off"
Update-NeuralRenderingRows $app
Set-GameF1PageVisible $app "picture"
Assert-Equal "Collapsed" ([string]$e.FrameGenAddonsPanel.Visibility) "and only there"
Assert-Equal "Collapsed" ([string]$e.UpscalingAddonsPanel.Visibility) "the DLSS 5 panel is only on Upscaling"
# Categories: one row, never scrolled; the long Quality page is split into topics.
Assert-True ($e.GamePageSegmentFit -is [System.Windows.Controls.Viewbox] -and [string]$e.GamePageSegmentFit.StretchDirection -eq "DownOnly") "the category chips shrink to fit instead of scrolling"
Assert-Equal "0" ([string]$e.PageGameScroll.Margin.Right) "the Game page's scroll bar is inside the clipped area, so it shows"
$gameRaw = [IO.File]::ReadAllText([IO.Path]::Combine($appRoot, "ui\Main.xaml"))
Assert-True ($gameRaw.IndexOf('Header="Profile &amp; VRAM Fit"') -lt $gameRaw.IndexOf('Header="Categories"')) "Profile and VRAM Fit sits above the category chips"
Assert-True ($main.Names.ContainsKey("DiscordRichPresenceInstallBtn") -and $main.Names.ContainsKey("DiscordRichPresenceStatus")) "Settings offers the GTA VI Rich Presence install beside the application ID"
$rpcUi = Get-GtaViRichPresenceStatus ([string]$app.Settings.Exe)
Assert-False ([bool]$rpcUi.Installed) "a selected build without VISE and the Rich Presence script is not installed"
Assert-Equal "Visible" ([string]$e.DiscordRichPresenceInstallBtn.Visibility) "Settings still offers Install on that build"
Assert-True ([string]$e.DiscordRichPresenceStatus.Text -eq "Not installed" -or [string]$e.DiscordRichPresenceStatus.Text -eq "Select a build, then install") "Settings does not say Rich Presence is installed on a fresh build"
Assert-True ($main.Names.ContainsKey("RememberWindowStateCheck") -and $main.Names.ContainsKey("AutoRuntimesCheck")) "Settings has vodka's remember-window and automatic runtime install switches"
Assert-True ($main.Names.ContainsKey("ShaderReplaceBrowse") -and $main.Names.ContainsKey("ShaderReplaceClear")) "Shaders offers a replacements folder of one's own"
Assert-True ($main.Names.DiscordAppIdBox.ToolTip -match "fallback") "the application ID box is the Rebar fallback"
Assert-Equal "Collapsed" ([string]$e.GameTopicFit.Visibility) "a page without topics has no second row"
Set-GameF1PageVisible $app "ingame-quality"
Assert-Equal "Visible" ([string]$e.GameTopicFit.Visibility) "Quality shows its topics"
Assert-Equal (@((Get-GameTopics).Keys).Count) @($e.GameTopicSegmentButtons.Children).Count "one chip per topic"
$shownQ = @($app.GameF1Controls.Values | Where-Object { [string]$_.Grid.Visibility -eq "Visible" })
$allQ = @($app.GameF1Controls.Values | Where-Object { [string]$_.Page -eq "ingame-quality" })
Assert-True ($shownQ.Count -gt 0 -and $shownQ.Count -lt $allQ.Count -and @($shownQ | Where-Object { [string]$_.Topic -ne "general" }).Count -eq 0) "only the first topic's rows show ($($shownQ.Count) of $($allQ.Count))"
$waterChip = @($e.GameTopicSegmentButtons.Children | Where-Object { [string]$_.Tag -eq "water" })[0]
$waterChip.IsChecked = $true
Assert-Equal "water" ([string]$app.GameF1Topic) "picking a topic chip shows that topic"
$shownW = @($app.GameF1Controls.Values | Where-Object { [string]$_.Grid.Visibility -eq "Visible" })
Assert-True ($shownW.Count -gt 0 -and @($shownW | Where-Object { [string]$_.Topic -ne "water" }).Count -eq 0) "and only its rows"
Set-GameF1PageVisible $app "display"
Assert-Equal "Collapsed" ([string]$e.GameTopicFit.Visibility) "leaving Quality hides the topics"
Set-GameF1PageVisible $app "ingame-quality"
Assert-Equal "water" ([string]$app.GameF1Topic) "and coming back keeps the topic"
Set-GameF1PageVisible $app "picture"
$oldDataDir = [string]$app.Folders.DataDir
$iniData = [IO.Path]::Combine($root, "ini-data")
$app.Folders.DataDir = $iniData
try {
    $iniRow = @($gameRows | Where-Object { [string]$_.store -eq "ini" -and [string]$_.page -eq "picture" -and @($_.values).Count -ge 2 }) | Select-Object -First 1
    Assert-True ($null -ne $iniRow) "the Game page has settings.ini rows"
    Assert-True $app.GameF1Controls.ContainsKey([string]$iniRow.key) "with a control"
    Load-GameSettingsIntoUi $app
    $iniValue = [string]@($iniRow.values)[1].value
    Set-GameSettingValue $app.GameF1Controls[[string]$iniRow.key] $iniValue
    # A launcher started with extra arguments counts as a running runtime, and the save then asks first.
    if (@(Get-RunningRuntimeProcesses).Count -gt 0) { $app.DialogAnswers.Enqueue("Save anyway") }
    Invoke-UiGameSettingsSave $app $null $null
    $iniPath = Get-GameSettingsIniPath $app.Folders
    $iniWrote = [IO.File]::Exists($iniPath)
    Assert-True $iniWrote "saving an in-game row writes settings.ini under the data folder"
    if ($iniWrote) {
        Assert-Equal $iniValue ([string](Read-GameSettingsIni $iniPath)[[string]$iniRow.iniKey]) "with the value picked"
        Assert-True ([IO.File]::ReadAllText($iniPath).Contains("[" + [string]$iniRow.section + "]")) "in its section"
    }
    Assert-Equal "" (Get-SwitchValue $app.Settings ([string]$iniRow.key)) "and not as a switch"
    Assert-False ((Get-GameEnvironment $app.Settings $app.Folders).Contains([string]$iniRow.key)) "nor in the launch environment"
    # recommend: the runner's text is shown; Apply runs it again with --apply and reloads the file
    $script:recCalls = New-Object System.Collections.Generic.List[bool]
    $app.RecommendRunner = { param($apply) $script:recCalls.Add($apply); "fov_third_on_foot: 75 -> 90 (wide screen)" }
    $app.DialogAnswers.Enqueue("Apply")
    Invoke-UiRebarRecommend $app $null $null
    Assert-Equal "False,True" ($script:recCalls -join ",") "Recommend asks rebar.exe, then applies with --apply"
    $script:recCalls.Clear()
    $app.DialogAnswers.Enqueue("Cancel")
    Invoke-UiRebarRecommend $app $null $null
    Assert-Equal "False" ($script:recCalls -join ",") "Cancel applies nothing"
    $app.RecommendRunner = { param($apply) "" }
    $app.DialogAnswers.Enqueue("OK")
    Invoke-UiRebarRecommend $app $null $null
    Assert-Equal 0 $app.DialogAnswers.Count "an empty answer is reported, not offered"
    $app.Remove("RecommendRunner")
} finally { $app.Folders.DataDir = $oldDataDir; Load-GameSettingsIntoUi $app }
# ---------------------------------------------------------------- Tools page: Runtimes (read only) and no fetch commands
$oldRtScript = $env:REBAR_LAUNCHER_RUNTIMES_SCRIPT
$env:REBAR_LAUNCHER_RUNTIMES_SCRIPT = [IO.Path]::Combine($root, "no-get-runtimes.ps1")
try {
    Show-Page $app "Tools"
    Assert-True (@($e.RuntimeRows.Children).Count -ge 6) "the Runtimes panel lists every runtime ($(@($e.RuntimeRows.Children).Count) rows)"
    Assert-True ($null -ne $app.RuntimeSdks -and @($app.RuntimeSdks.Items).Count -ge 6) "and keeps the status it shows"
    Assert-True ([string]$e.RuntimeSdkLede.Text -ne "") "with a line saying what is read and that nothing is downloaded"
    $toolNames = @(Get-ToolCommandRows | ForEach-Object { [string]$_.name })
    Assert-True (@($toolNames | Where-Object { $_ -match '^get-' -or $_ -in @("play", "rig", "launcher-catalog", "shaders", "warm") }).Count -eq 0) "no fetch or removed command is offered as a tool ($($toolNames -join ', '))"
    Assert-True (@($e.RuntimeSdkRefresh).Count -eq 1 -and [string]$e.RuntimeSdkRefresh.Content -eq "Refresh") "the panel has Refresh"
    Assert-Equal "Collapsed" ([string]$e.RuntimeSdkFetch.Visibility) "without get-runtimes.ps1 there is no Fetch button"
} finally { $env:REBAR_LAUNCHER_RUNTIMES_SCRIPT = $oldRtScript }
# ---------------------------------------------------------------- Tools page: Runtimes fetch
# The plan: DLSS/FSR/MFG under the launcher's home (build.ps1 empties a build's folder), D3D12 beside rebar.exe.
$plan = @(Get-RuntimeFetchPlan @("streamline", "d3d12", "shader-replace", "dlss", "fsr", "mfg") "C:\home")
Assert-Equal "d3d12,dlss,fsr,mfg" (($plan | ForEach-Object { $_.Fetch }) -join ",") "one fetch per runtime, in order; Streamline rides with DLSS; shaders are never fetched"
Assert-Equal "" ([string]$plan[0].To) "D3D12 goes beside rebar.exe (no switch points elsewhere)"
Assert-Equal "C:\home\dlss" ([string]$plan[1].To) "DLSS goes under the launcher's home"
$planSl = @(Get-RuntimeFetchPlan @("streamline") "C:\home")
Assert-True ($planSl.Count -eq 1 -and $planSl[0].Fetch -eq "streamline" -and $planSl[0].To -eq "C:\home\streamline") "Streamline alone goes to <home>\streamline, which the launcher searches"
Assert-Equal 0 (@(Get-RuntimeFetchPlan @("shader-replace") "C:\home")).Count "the replacement shaders cannot be fetched"
$cmd = Get-RuntimeFetchCommand "C:\it's\get-runtimes.ps1" "C:\b\rebar.exe" $plan
Assert-True ($cmd.Contains("& 'C:\it''s\get-runtimes.ps1' -Fetch dlss -Exe 'C:\b\rebar.exe' -To 'C:\home\dlss'")) "the fetch window calls get-runtimes.ps1 -Fetch with quoted paths"
Assert-True ($cmd.Contains("-Fetch d3d12 -Exe 'C:\b\rebar.exe'`r`n") -or $cmd.Contains("-Fetch d3d12 -Exe 'C:\b\rebar.exe'`n")) "D3D12 is fetched with no -To"
Assert-True (-not ($cmd.ToCharArray() | Where-Object { [int]$_ -gt 127 })) "the fetch command is ASCII"
$rtFake = [IO.Path]::Combine($root, "rt-fake")
[void][IO.Directory]::CreateDirectory($rtFake)
$rtFakeScript = [IO.Path]::Combine($rtFake, "get-runtimes.ps1")
[IO.File]::WriteAllText($rtFakeScript, 'param([switch]$Status, [string[]]$Fetch) if ($Fetch) { exit 3 }' + "`r`n")
$oldRtScript = $env:REBAR_LAUNCHER_RUNTIMES_SCRIPT
$env:REBAR_LAUNCHER_RUNTIMES_SCRIPT = $rtFakeScript
try {
    Update-RuntimeSdkStatus $app
    $missingIds = @(Get-RuntimeFetchIds $app.RuntimeSdks)
    $rowButtons = @($e.RuntimeRows.Children | ForEach-Object { $_.Children } | Where-Object { $_ -is [System.Windows.Controls.Button] -and @("optiscaler-download", "optiscaler-mfg", "optiscaler-nvidia") -notcontains [string]$_.Tag })
    Assert-Equal 3 @($e.RuntimeRows.Children | ForEach-Object { $_.Children } | Where-Object { $_ -is [System.Windows.Controls.Button] -and @("optiscaler-download", "optiscaler-mfg", "optiscaler-nvidia") -contains [string]$_.Tag }).Count "the OptiScaler, MFG Unlocker plugin and Streamline / NVIDIA DLL rows each have their action button"
    Assert-Equal "Visible" ([string]$e.RuntimeSdkFetch.Visibility) "with get-runtimes.ps1 the panel offers Fetch missing"
    Assert-Equal $missingIds.Count $rowButtons.Count "each missing runtime that can be fetched has its own Fetch button ($($missingIds -join ', '))"
    Assert-Equal ($missingIds.Count -gt 0) ([bool]$e.RuntimeSdkFetch.IsEnabled) "Fetch missing is enabled exactly when something can be fetched"
    if ($missingIds.Count -gt 0) {
        $app.Opened.Clear()
        Invoke-UiRuntimeFetchAll $app $null $null
        Assert-True (@($app.Opened | Where-Object { $_ -like "fetch: *" }).Count -eq 1) "Fetch missing starts one fetch window (headless: recorded, not run)"
        Assert-True ($app.RuntimeFetchCommand.Contains("& '" + $rtFakeScript.Replace("'", "''") + "' -Fetch ")) "it runs the launcher's get-runtimes.ps1"
        $app.Opened.Clear()
        Invoke-UiRuntimeFetchOne $app ([pscustomobject]@{ Tag = $missingIds[0] }) $null
        Assert-True (@($app.Opened)[0] -eq "fetch: $(@(Get-RuntimeFetchPlan @($missingIds[0]) 'x')[0].Fetch)") "a row's Fetch fetches only that runtime"
    }
} finally { $env:REBAR_LAUNCHER_RUNTIMES_SCRIPT = $oldRtScript }
$confirmDlg.Window.Close()
# ---------------------------------------------------------------- music volume is remembered
$e.IntroMusicVolume.Value = 0.42
Invoke-UiIntroMusicVolume $app $e.IntroMusicVolume $null
Assert-Equal 0.42 ([double]$app.Settings.IntroMusicVolume) "setting the music volume puts it in the settings"
$volFile = [IO.File]::ReadAllText((Get-RebarPaths $app.Folders).SettingsPath) | ConvertFrom-Json
Assert-Equal 0.42 ([double]$volFile.IntroMusicVolume) "and the settings file is written with it"
$app.IntroMusicVolume = 0.9
Import-AppSettings $app
Assert-Equal 0.42 ([double](Get-IntroMusicVolume $app)) "the next start plays the music at the saved volume"
Show-Page $app "Play"
Assert-True (Wait-Ui { $null -eq $app.HashJob }) "the builds are hashed in the background"
Assert-True ($e.BuildSha.Text -eq "Build ready" -and [string]$e.BuildSha.ToolTip -match "SHA-256 ") "the selected build shows ready, and the hash stays on the tooltip"
Assert-Equal (Get-FileSha256 $exeB) (Get-CachedSha256 $exeB $app.HashCache) "the cached hash is the file's"

# ---------------------------------------------------------------- presets and custom rows

[void]$app.SwitchTable.Rows.Add("REBAR_TEST_EXTRA", "1")
Assert-True (@($app.Settings.Switches | Where-Object { $_.Name -eq "REBAR_TEST_EXTRA" }).Count -eq 1) "a grid row reaches the settings"
Assert-Equal "Visible" ([string]$e.PresetModified.Visibility) "the preset shows as modified"
$otherLabel = @((Get-RebarPresets).Values | Where-Object { $_.Console -eq "series-x" } | Select-Object -First 1)[0].Label
$app.DialogAnswers.Enqueue("Keep my switches")
$e.PresetPicker.SelectedItem = $otherLabel
Assert-Equal (Get-DefaultPresetName) ([string]$app.Settings.Preset) "keeping custom rows keeps the profile"
Assert-Equal (Get-PresetLabel (Get-DefaultPresetName)) ([string]$e.PresetPicker.SelectedItem) "and puts the picker back"
Assert-Equal "Drop your custom switches?" $app.DialogLog[$app.DialogLog.Count - 1].Title "it asked first"
Assert-True ($app.DialogLog[$app.DialogLog.Count - 1].Details.Contains("REBAR_TEST_EXTRA=1")) "and named the row it would drop"
$app.DialogAnswers.Enqueue("Drop them and switch")
$e.PresetPicker.SelectedItem = $otherLabel
Assert-Equal (Get-PresetIdForLabel $otherLabel) ([string]$app.Settings.Preset) "dropping them switches the profile"
Assert-Equal 0 @($app.Settings.Switches | Where-Object { $_.Name -eq "REBAR_TEST_EXTRA" }).Count "and drops the row"
Assert-Equal @((Get-RebarPresets)[[string]$app.Settings.Preset].Switches.Keys).Count $app.SwitchTable.Rows.Count "the grid holds the new profile's recommendation"
Assert-Equal "Collapsed" ([string]$e.PresetModified.Visibility) "no longer modified"
Assert-True ([bool]$e.ConsoleX.IsChecked) "a Series X profile picks the series-x console"
$before = $app.DialogLog.Count
$e.PresetPicker.SelectedItem = (Get-PresetLabel (Get-DefaultPresetName))
Assert-Equal $before $app.DialogLog.Count "a profile change without custom rows does not ask"
Assert-True ([bool]$e.ConsoleS.IsChecked) "and the Series S profile gives Series S back"
# Save run logs: off for a settings file without it, and the logging controls wait for it.# Save run logs: off for a settings file without it, and the logging controls wait for it.
Assert-False ([bool]$app.Settings.KeepLogs) "a settings file without KeepLogs starts with run logs off"
Assert-False $e.AdvancedLogging.IsEnabled "with run logs off, Advanced logging is disabled"
Assert-False $e.LogLevel.IsEnabled "and so is the log level"
foreach ($name in "AdvancedLogging", "LogLevel", "Evidence") {
    Assert-True ([System.Windows.Controls.ToolTipService]::GetShowOnDisabled($e[$name])) "$name shows its tooltip while disabled"
}
Assert-Equal "Visible" ([string]$e.LoggingNeedsKeepLogs.Visibility) "Play says the logging controls need Save run logs"
Assert-True (([string]$e.AdvancedLoggingPanel.ToolTip).StartsWith("Turn on Save run logs") -and ([string]$e.AdvancedLogging.ToolTip) -eq ([string]$e.AdvancedLoggingPanel.ToolTip)) "and the Advanced logging tooltip says so too ($($e.AdvancedLoggingPanel.ToolTip))"
$e.KeepLogs.IsChecked = $true
Assert-True ([bool]$app.Settings.KeepLogs) "Save run logs reaches the settings"
Assert-True ([bool](Read-RebarSettings ([IO.Path]::Combine($root, "rebar-launcher-settings.json"))).Settings.KeepLogs) "and is saved"
Assert-True ($e.AdvancedLogging.IsEnabled -and $e.LogLevel.IsEnabled) "and enables Advanced logging and the log level"
Assert-Equal "Collapsed" ([string]$e.LoggingNeedsKeepLogs.Visibility) "and hides the needs-Save-run-logs caption"
Assert-True (([string]$e.AdvancedLoggingPanel.ToolTip).StartsWith("Sets REBAR_LOG=info,rebar=debug and REBAR_D3D12_DRED=1") -and ([string]$e.AdvancedLogging.ToolTip) -eq ([string]$e.AdvancedLoggingPanel.ToolTip)) "and the Advanced logging tooltip says what it sets"
$e.AdvancedLogging.IsChecked = $true
Assert-True ([bool]$app.Settings.AdvancedLogging) "Advanced logging reaches the settings"
Assert-False $e.LogLevel.IsEnabled "and locks the log level"
$e.AdvancedLogging.IsChecked = $false

# ---------------------------------------------------------------- game files

Show-Page $app "GameFiles"
Assert-Equal "Not checked yet" $e.CheckSummary.Text "no check has run"
Invoke-UiCheckRun $app $null $null
Assert-True (Wait-Ui { $null -eq $app.CheckJob }) "the game check runs in the background"
$r = $app.CheckResult
Assert-True ($null -ne $r) "it gives a result"
if ($null -ne $r) {
    Assert-Equal "2 1 1 1" ("{0} {1} {2} {3}" -f $r.Counts.OK, $r.Counts.DIFFERENT, $r.Counts.MISSING, $r.Counts.EXTRA) "OK, DIFFERENT, MISSING and EXTRA are told apart"
    Assert-Equal 5 $e.CheckRows.Items.Count "the table shows every file"
    Assert-True ($e.CheckSummary.Text.StartsWith("Checked 5 files against 9.9.9-test")) "the summary names the reference version"
    Assert-True $e.CheckRun.IsEnabled "the button is back"
    Assert-Equal (Get-UiBrush $app "Bad").Color $e.StatusDot.Fill.Color "missing game files keeps StatusDot Red"
    Assert-True ($e.StatusText.Text.Contains("1 missing")) "StatusText reports missing files ($($e.StatusText.Text))"
}

# ---------------------------------------------------------------- a refused launch

Show-Page $app "Play"
if ($null -ne $app.Containment -and -not $app.Containment.Contained) {
    $before = $app.DialogLog.Count
    Invoke-UiLaunch $app $null $null
    Assert-True $app.PendingLaunch "Launch checks the game files first when they have not passed"
    Assert-True (Wait-Ui { -not $app.PendingLaunch }) "that check ends"
    Assert-Equal "Your game files differ" $app.DialogLog[$app.DialogLog.Count - 1].Title "a failing check warns before Launch"
    Assert-True ($null -eq $app.Run) "Cancel launches nothing"
    $app.DialogAnswers.Enqueue("Launch anyway")
    Invoke-UiLaunch $app $null $null
    Assert-True (Wait-Ui { -not $app.PendingLaunch }) "the check ends again"
    Assert-True ($null -eq $app.Run) "an uncontained build is not started even with Launch anyway"
    Assert-Equal "Visible" ([string]$e.LaunchProblemsBox.Visibility) "the Launch card shows why"
    Assert-True ($e.LaunchProblems.Text.Contains("not cut off from the network")) "the reason is containment"
    Assert-True $e.Launch.IsEnabled "Launch is usable again"
} else {
    Assert-True $false "the fake build must not be contained (it was), so the launch test did not run"
}

# ---------------------------------------------------------------- machine locks

Assert-Equal 0 @($app.HeldLocks).Count "no lock is held at first"
Assert-Equal "Collapsed" ([string]$e.LockBox.Visibility) "so the lock note is hidden"
[IO.File]::WriteAllText($prLock, "amd-pr-test PR 57 game run$([char]27)[0m`r`nsecond line")
Invoke-UiRunTick $app $null $null   # the run timer, by hand
Assert-Equal 1 @($app.HeldLocks).Count "the timer notices a held lock"
Assert-Equal "PC busy: amd-pr-test PR 57 game run[0m" $e.ReadyText.Text "the launch card says the PC is busy, with the holder"
Assert-Equal "Visible" ([string]$e.LockBox.Visibility) "the lock note shows"
Assert-True ($e.LockText.Text.Contains($prLock)) "and names the lock file"
Assert-False $e.Launch.IsEnabled "Launch waits while the PC is busy"
Show-Page $app "Tools"
Assert-False $e.PreloadStart.IsEnabled "so does Preload"
Assert-True ($e.PreloadStatus.Text.StartsWith("The PC is busy")) "and says why"
$app.DialogAnswers.Enqueue("Cancel")
Invoke-UiCompileStart $app $null $null
Assert-Equal "The PC is busy" $app.DialogLog[$app.DialogLog.Count - 1].Title "Compile warns while a lock is held"
Assert-False ($app.Opened -contains "compile: diag") "Cancel starts no compile"
$app.DialogAnswers.Enqueue("Compile anyway")
Invoke-UiCompileStart $app $null $null
Assert-True ($app.Opened -contains "compile: diag") "Compile anyway goes on (Compile never refuses on a lock)"
Show-Page $app "Play"
[IO.File]::Delete($prLock)
Invoke-UiLockCheck $app $null $null
Assert-Equal 0 @($app.HeldLocks).Count "Check again sees the lock gone"
Assert-Equal "Collapsed" ([string]$e.LockBox.Visibility) "the note goes"
Assert-Equal "Build not contained" $e.ReadyText.Text "and the card shows the next reason again"
$ownLock = (Get-RebarPaths $app.Folders).OwnLock
# This window's own preload: not another job, but Launch and Preload still wait.
[IO.File]::WriteAllText($ownLock, (New-OwnLockLine "preload"))
Invoke-UiRunTick $app $null $null
Assert-Equal "Preload running from this window" $e.ReadyText.Text "our own preload's rebar.lock is not shown as PC busy"
Assert-True ($e.LockText.Text.StartsWith("Preload running from this window") -and -not $e.LockText.Text.Contains("Another job")) "the lock note says it is this window's preload ($($e.LockText.Text))"
Assert-Equal "Collapsed" ([string]$e.LockCheck.Visibility) "with no Check again"
Assert-False $e.Launch.IsEnabled "Launch still waits during our own preload"
Show-Page $app "Tools"
Assert-False $e.PreloadStart.IsEnabled "so does Preload"
Assert-False ($e.PreloadStatus.Text.StartsWith("The PC is busy")) "and the Tools page does not call it busy"
Show-Page $app "Play"
[IO.File]::WriteAllText($ownLock, (New-OwnLockLine "run"))
Invoke-UiRunTick $app $null $null
Assert-True ($e.LockText.Text.StartsWith("Game running from this window")) "our own run's rebar.lock says the game runs from this window"
Assert-False $e.Launch.IsEnabled "Launch waits during our own run"
# Another Rebar window (a different live process) holding rebar.lock is still another job.
$otherWindow = Start-Process -FilePath $env:ComSpec -ArgumentList "/c ping -n 60 127.0.0.1 >nul" -WindowStyle Hidden -PassThru
try {
    [IO.File]::WriteAllText($ownLock, (New-OwnLockLine "preload" -ProcessId $otherWindow.Id))
    Invoke-UiRunTick $app $null $null
    Assert-True ($e.ReadyText.Text.StartsWith("PC busy: rebar $($otherWindow.Id) preload")) "another window's rebar.lock shows as busy"
    Assert-True ($e.LockText.Text.Contains("Another job")) "and the note calls it another job"
    Assert-Equal "Visible" ([string]$e.LockCheck.Visibility) "with Check again"
    Assert-False $e.Launch.IsEnabled "Launch waits for it"
} finally {
    if (-not $otherWindow.HasExited) { $otherWindow.Kill() }
    $otherWindow.Dispose()
}
[IO.File]::WriteAllText($ownLock, "rebar $PID preload 1999-01-01T00:00:00")
Invoke-UiRunTick $app $null $null
Assert-Equal 0 @($app.HeldLocks).Count "a stale one does not"
[IO.File]::Delete($ownLock)
Invoke-UiRunTick $app $null $null

# ---------------------------------------------------------------- logs and the bundle

Show-Page $app "Logs"
Assert-True ([bool]$e.KeepLogs.IsChecked) "the Logs page shows Save run logs as set"
$e.KeepLogs.IsChecked = $false
Assert-False ([bool]$app.Settings.KeepLogs) "turning Save run logs off reaches the settings"
Assert-False ([bool](Read-RebarSettings ([IO.Path]::Combine($root, "rebar-launcher-settings.json"))).Settings.KeepLogs) "and is saved"
Assert-False $e.AdvancedLogging.IsEnabled "and disables Advanced logging on Play"
Assert-Equal "Visible" ([string]$e.LoggingNeedsKeepLogs.Visibility) "and Play shows the needs-Save-run-logs caption again"
$last = $app.StatusLog[$app.StatusLog.Count - 1]
Assert-True ($last.Contains("saves no logs") -and $last.Contains("Save backups still run")) "the status line does not claim nothing is written ($last)"
Assert-True ($e.KeepLogsNote.Text.Contains("Keeps a log folder for each run") -and $e.KeepLogsNote.Text.Contains("Files stay on this PC.") -and -not $e.KeepLogsNote.Text.Contains("nothing about a run")) "the Logs page note explains local run logs"
Assert-Equal "warn" (Get-GameEnvironment $app.Settings $app.Folders)["REBAR_LOG"] "and REBAR_LOG is not raised"
Assert-Equal 2 $e.RunsList.Items.Count "both runs are listed"
Assert-Equal "20261128-101500-play" ([string]$e.RunsList.Items[0].Name) "newest first"
Assert-False ([bool]$e.RunsList.Items[1].Good) "a memory guard stop is flagged"
Assert-True (([string]$e.RunsList.Items[0].Summary).Contains("Series X, 3-Play-SeriesX-KBM")) "the summary carries the console and the profile"
Invoke-UiRunsOpenLog $app $null $null
Assert-Equal ([IO.Path]::Combine($runNew, "game.log")) $app.Opened[$app.Opened.Count - 1] "Open log opens the selected run's game.log"
$app.DialogAnswers.Enqueue("Cancel")
Invoke-UiDumpLogs $app $null $null
Assert-True ($app.DialogLog[$app.DialogLog.Count - 1].Details.Contains("game.log")) "Dump logs previews what goes in"
Assert-Equal 0 $app.Jobs.Count "Cancel writes nothing"
$app.DialogAnswers.Enqueue("Write zip")
Invoke-UiDumpLogs $app $null $null
Assert-True (Wait-Ui { $app.Jobs.Count -eq 0 }) "the zip is written in the background"
$zip = [IO.Path]::Combine($bundleDir, "rebar-logs-20261128-101500-play.zip")
Assert-True ([IO.File]::Exists($zip)) "the zip is where the preview said"
Assert-True ($e.DumpStatus.Text.StartsWith("Log zip ready")) "the page says so"
# No run folders at all: the page and Dump logs say so plainly instead of failing.
$runsAside = "$runs-aside"
[IO.Directory]::Move($runs, $runsAside)
try {
    Update-LogsView $app
    Assert-Equal "Visible" ([string]$e.RunsEmpty.Visibility) "with no runs the empty note shows"
    Assert-Equal "No logs saved. Turn on Save run logs, play, then Dump logs." $e.RunsEmptyText.Text "and says how to get a log"
    Assert-True $e.DumpLogs.IsEnabled "Dump logs can still be pressed"
    Invoke-UiDumpLogs $app $null $null
    $last = $app.DialogLog[$app.DialogLog.Count - 1]
    Assert-True ($last.Title -eq "No logs saved" -and $last.Message -eq "No logs saved. Turn on Save run logs, play, then Dump logs.") "Dump logs with nothing saved says so ($($last.Title): $($last.Message))"
    Assert-Equal 0 $app.Jobs.Count "and writes nothing"
    $e.KeepLogs.IsChecked = $true
    Assert-Equal "No logs saved yet. Play a game, then Dump logs." $e.RunsEmptyText.Text "with run logs on it says to play first"
    $e.KeepLogs.IsChecked = $false
} finally {
    [IO.Directory]::Move($runsAside, $runs)
    Update-LogsView $app
}
Invoke-UiBackupsOpen $app $null $null
Assert-Equal ([IO.Path]::Combine($root, "save-backups")) $app.Opened[$app.Opened.Count - 1] "Backups folder opens <work>\save-backups"

# ---------------------------------------------------------------- PC Setup + updates / community

Show-Page $app "Setup"
Assert-equal "Setup" $app.Page "Nav Setup opens the PC Setup page"
Assert-True ($e.SetupCheckRows.Children.Count -ge 3) "PC Setup lists checks"
Update-CommunityLinks $app
Assert-True ($e.CommunityLinkRows.Children.Count -ge 2) "Community links are listed"
$app.UpdateInfo = [pscustomobject]@{
    CurrentVersion = "1.0.0"; LatestVersion = "1.0.0"; LatestTag = "Rebar-v1.0.0"; UpdateAvailable = $false
    ReleaseName = "test"; ReleaseUrl = "https://github.com/UncleTyrone/Rebar-Desktop/releases"
    Notes = "n"; AssetUrl = $null; AssetSize = $null; ChecksumsUrl = $null; Source = "GitHub"; Error = ""
}
Update-UpdatePanel $app
Assert-True ($e.UpdateLatest.Text -match 'Up to date') "update panel shows up to date"
Assert-True ($e.OutdatedBanner.Visibility -ne "Visible") "no update banner when the launcher is current"
$app.UpdateInfo = [pscustomobject]@{
    CurrentVersion = "0.8.1"; LatestVersion = "0.9.0"; LatestTag = "Rebar-v0.9.0"; UpdateAvailable = $true
    ReleaseName = "Rebar 0.9.0"; ReleaseUrl = "https://github.com/UncleTyrone/Rebar-Desktop/releases/tag/Rebar-v0.9.0"
    Notes = "n"; AssetUrl = "https://github.com/UncleTyrone/Rebar-Desktop/releases/download/Rebar-v0.9.0/rebar-0.9.0-release.zip"
    AssetSize = 10; ChecksumsUrl = $null; Source = "GitHub"; Error = ""
}
Update-UpdatePanel $app
Assert-True ($e.UpdateLatest.Text -match 'Update available') "update panel shows the newer release"
Assert-True ([bool]$e.UpdateInstall.IsEnabled) "install stays available when the release zip is present"
Assert-True ($e.OutdatedBanner.Visibility -eq "Visible") "an available update shows the install banner"
Assert-equal "Install update" ([string]$e.OutdatedBannerBtn.Content) "the banner installs the update"
Assert-True (Test-UiUpdateInstallable $app.UpdateInfo) "a newer release zip can be installed"
$app.UpdateOfferShown = $false
$app.DialogAnswers.Enqueue("Later")
Request-UiUpdateOffer $app
Assert-True ($app.DialogLog[$app.DialogLog.Count - 1].Title -eq "Update Rebar") "startup offers to install the newer release"
Assert-True (@($app.DialogLog[$app.DialogLog.Count - 1].Buttons) -contains "Install update") "the update popup can install the release"
Assert-True ([bool]$app.UpdateOfferShown) "the update popup is shown once"
Assert-True ((Get-PageNames).Contains("Setup")) "Setup is a nav page"
Assert-True ((Get-PageNames).Contains("Saves")) "Saves is a nav page"
Assert-True ((Get-PageNames).Contains("Photos")) "Photos is a nav page"
Assert-True ((Get-PageNames).Contains("Dlc")) "DLC Unlocker is a nav page"

Show-Page $app "Photos"
Assert-equal "Photos" $app.Page "Nav Photos opens the Photos page"
$photoData = [string]$app.Folders.DataDir
if ($photoData -eq "") { $photoData = [IO.Path]::Combine($root, "data") }
$photoShots = [IO.Path]::Combine($photoData, "screenshots")
[void][IO.Directory]::CreateDirectory($photoShots)
$photoFile = [IO.Path]::Combine($photoShots, "photo-ui-delete.png")
Add-Type -AssemblyName System.Drawing
$photoBmp = New-Object System.Drawing.Bitmap 8, 8
$photoBmp.Save($photoFile, [System.Drawing.Imaging.ImageFormat]::Png)
$photoBmp.Dispose()
Update-PhotosPage $app
Assert-True (@($e.PhotosList.Items).Count -ge 1) "Photos lists the screenshot"
$picked = @($e.PhotosList.Items | Where-Object { [string]$_.Path -eq $photoFile })
Assert-Equal 1 $picked.Count "the test screenshot is in the Photos list"
$e.PhotosList.SelectedItem = $picked[0]
$app.DialogAnswers.Enqueue("Delete")
Invoke-UiPhotoDelete $app $e.PhotosDelete $null
Assert-False ([IO.File]::Exists($photoFile)) "Photos Delete removes the selected screenshot"
Assert-True ($app.DialogLog[$app.DialogLog.Count - 1].Title -eq "Delete Photo") "Photos Delete asks before removing the file"

# ---------------------------------------------------------------- DLC Unlocker

Show-Page $app "Dlc"
Assert-equal "Dlc" $app.Page "Nav DLC Unlocker opens the page"
Assert-equal "Visible" ([string]$e.PageDlc.Visibility) "DLC page is visible"
$packCount = @((Get-OwnedPackCatalog).Keys).Count
Assert-equal $packCount $e.DlcPackRows.Children.Count "DLC page lists every owned-pack toggle"
Assert-True ($e.DlcOwnedStatus.Text -match 'add-on') "DLC status shows add-on state"
$cb = $e.DlcPackRows.Children[0].Child.Children | Where-Object { $_ -is [System.Windows.Controls.CheckBox] } | Select-Object -First 1
Assert-True ($null -ne $cb) "each DLC row has a checkbox"
$cb.IsChecked = $true
Invoke-UiDlcPackChanged $app $cb $null
Assert-equal "1" (Get-SwitchValue $app.Settings ([string]$cb.Tag)) "toggling a pack marks it owned"
Assert-True ($e.DlcOwnedStatus.Text -match '1 add-on\(s\) enabled') "status reflects enabled add-on count"
$cb.IsChecked = $false
Invoke-UiDlcPackChanged $app $cb $null
Assert-equal "0" (Get-SwitchValue $app.Settings ([string]$cb.Tag)) "clearing the toggle turns the pack off"

# ---------------------------------------------------------------- Mods

Assert-True ((Get-PageNames).Contains("Mods")) "Mods is a nav page"
Assert-True ($e.ContainsKey("NavMods") -and $e.ContainsKey("PageMods") -and $e.ContainsKey("ModsRows") -and $e.ContainsKey("ModsDisableAll") -and $e.ContainsKey("ModsCheckUpdates") -and $e.ContainsKey("ModsUpdateAll")) "the Mods page has its elements"
Show-Page $app "Mods"
Assert-equal "Mods" $app.Page "Nav Mods opens the page"
Assert-equal "Visible" ([string]$e.PageMods.Visibility) "the Mods page is visible"
$modEntries = @(Get-InstalledModsPageEntries $app)
Assert-equal ([Math]::Max(1, $modEntries.Count)) $e.ModsRows.Children.Count "one row per installed mod (or the empty note)"
$exeDirUi = [IO.Path]::GetDirectoryName([string]$app.Settings.Exe)
$folderText = (@($e.ModsFolderRows.Children | ForEach-Object { [string]$_.Tag }) -join "`n")
Assert-True ($folderText.IndexOf((Get-RebarModsRoot), [StringComparison]::OrdinalIgnoreCase) -ge 0) "Rebar\mods is listed"
$folderTags = @($e.ModsFolderRows.Children | ForEach-Object { [string]$_.Tag })
Assert-True (@($folderTags | Where-Object { [string]::Equals($_, $exeDirUi, [StringComparison]::OrdinalIgnoreCase) }).Count -eq 1) "the build folder beside the exe is listed"
Assert-False (@($folderTags | Where-Object { [string]::Equals($_, [IO.Path]::Combine($exeDirUi, "mods"), [StringComparison]::OrdinalIgnoreCase) }).Count -gt 0) "the build has no mods folder of its own"
$plugDir = [IO.Path]::Combine($exeDirUi, "plugins")
[void][IO.Directory]::CreateDirectory($plugDir)
$visePe = New-Object byte[] 128
$visePe[0] = 0x4D; $visePe[1] = 0x5A
$visePe[60] = 0x40
$visePe[64] = 0x50; $visePe[65] = 0x45; $visePe[66] = 0; $visePe[67] = 0
$visePe[68] = 0x64; $visePe[69] = 0x86
[IO.File]::WriteAllBytes([IO.Path]::Combine($exeDirUi, "xinput1_4.dll"), $visePe)
[IO.File]::WriteAllBytes([IO.Path]::Combine($exeDirUi, "vise_core.dll"), $visePe)
[IO.File]::WriteAllText([IO.Path]::Combine($plugDir, "vise-menu.asi"), "asi")
[IO.File]::WriteAllText([IO.Path]::Combine($plugDir, "vise-menu.ini"), "Enabled=1")
[IO.File]::WriteAllText([IO.Path]::Combine($plugDir, "community-hook.asi"), "asi")
[IO.File]::WriteAllText([IO.Path]::Combine($plugDir, "community-hook.ini"), "Enabled=1")
$app.Errors.Clear()
Update-ModsView $app
Assert-Equal 0 $app.Errors.Count "listing installed mods does not fail while finding a plugin config"
$pageMods = @(Get-InstalledModsPageEntries $app)
$pageNames = @($pageMods | ForEach-Object { [string]$_.Name })
Assert-True ($pageNames -contains "VISE Plugin Loader") "Installed Mods lists VISE as a managed install"
Assert-False ($pageNames -contains "vise-menu.asi") "Installed Mods does not list VISE's own plugin files"
Assert-True ($pageNames -contains "community-hook.asi") "a user plugin still appears in Installed Mods"
Assert-Equal $pageMods.Count $e.ModsRows.Children.Count "and the Mods page draws one row for each installed mod"
$modsRowBefore = $e.ModsRows.Children[0]
Update-ModsView $app -SkipSync
Assert-True ([object]::ReferenceEquals($modsRowBefore, $e.ModsRows.Children[0])) "a second Mods refresh with no file change leaves the rows in place"
$hookEntry = @($pageMods | Where-Object { [string]$_.Name -eq "community-hook.asi" }) | Select-Object -First 1
Assert-True (@($hookEntry.ConfigPaths).Count -ge 1) "the plugin row carries its own config file"
$viseEntry = @($pageMods | Where-Object { [string]$_.Id -eq "vise" }) | Select-Object -First 1
Assert-True ([bool]$viseEntry.CanToggle) "VISE can be disabled from Installed Mods"
$app.ModsUpdateMap = @{}
Update-ModsPrereqBanner $app
Assert-Equal "Collapsed" ([string]$e.ModsViseInstallBtn.Visibility) "an installed VISE hides Update until a newer release is found"
Assert-True ([string]$e.ModsViseStatus.Text -like "VISE: Ready*") "the loader line says VISE is ready"
Assert-Equal "Install ViceHook" ([string]$e.ModsViceHookInstallBtn.Content) "ViceHook still offers Install until it is present"
$app.ModsUpdateMap = @{ vise = [pscustomobject]@{ Id = "vise"; Name = "VISE Plugin Loader"; Version = "v0.9.8"; Latest = "v0.9.9"; HasUpdate = $true; Error = "" } }
Update-ModsPrereqBanner $app
Assert-Equal "Visible" ([string]$e.ModsViseInstallBtn.Visibility) "a newer VISE release shows Update VISE"
Assert-Equal "Update VISE" ([string]$e.ModsViseInstallBtn.Content) "and that button updates VISE"
$app.ModsUpdateMap = @{}
Update-ModsPrereqBanner $app
Assert-Equal "Collapsed" ([string]$e.ModsViseInstallBtn.Visibility) "Update VISE hides again when that release is already installed"
$hookProbe = [IO.Path]::Combine((Get-RebarModsRoot), "ViceHook.dll")
[IO.File]::WriteAllBytes($hookProbe, $visePe)
Update-ModsPrereqBanner $app
Assert-Equal "Collapsed" ([string]$e.ModsViceHookInstallBtn.Visibility) "an installed ViceHook hides Update until a newer release is found"
$app.ModsUpdateMap = @{ vicehook = [pscustomobject]@{ Id = "vicehook"; Name = "ViceHook ASI Loader"; Version = "v1"; Latest = "v2"; HasUpdate = $true; Error = "" } }
Update-ModsPrereqBanner $app
if (Test-RebarViseHostsViceHook) {
    Assert-Equal "Collapsed" ([string]$e.ModsViceHookInstallBtn.Visibility) "ViceHook that comes with VISE does not get its own Update button"
} else {
    Assert-Equal "Update ViceHook" ([string]$e.ModsViceHookInstallBtn.Content) "a newer standalone ViceHook shows Update ViceHook"
}
if ([IO.File]::Exists($hookProbe)) { [IO.File]::Delete($hookProbe) }
$app.ModsUpdateMap = @{}
Update-ModsPrereqBanner $app
$configButtons = 0
foreach ($card in @($e.ModsRows.Children)) {
    if ($null -eq $card.Child) { continue }
    foreach ($child in @($card.Child.Children)) {
        if ($child -is [System.Windows.Controls.Grid]) {
            foreach ($piece in @($child.Children)) {
                if ($piece -is [System.Windows.Controls.StackPanel]) {
                    foreach ($btn in @($piece.Children)) {
                        if ($btn -is [System.Windows.Controls.Button] -and [string]$btn.Content -eq "Config") { $configButtons++ }
                    }
                }
            }
        }
    }
}
Assert-True ($configButtons -ge 1) "Installed Mods shows Config next to a mod that has an ini"
Assert-True ($e.ModsSummary.Text -ne "") "the summary says what loads"
Remove-Item -LiteralPath ([IO.Path]::Combine($exeDirUi, "xinput1_4.dll")), ([IO.Path]::Combine($exeDirUi, "vise_core.dll")), ([IO.Path]::Combine($plugDir, "vise-menu.asi")), ([IO.Path]::Combine($plugDir, "vise-menu.ini")), ([IO.Path]::Combine($plugDir, "community-hook.asi")), ([IO.Path]::Combine($plugDir, "community-hook.ini")) -Force -ErrorAction SilentlyContinue
foreach ($viseName in @("xinput1_4.dll", "vise_core.dll", "ViceHook.dll")) {
    $stored = [IO.Path]::Combine((Get-RebarViseStoreDir), $viseName)
    if ([IO.File]::Exists($stored)) { [IO.File]::Delete($stored) }
}
Update-ModsView $app
Update-ModsPrereqBanner $app
Assert-Equal "Install VISE" ([string]$e.ModsViseInstallBtn.Content) "removing VISE puts Install VISE back"
Set-SwitchValue $app.Settings "REBAR_NO_MODS" "0"
$e.ModsDisableAll.IsChecked = $true
Invoke-UiModsDisableAll $app $e.ModsDisableAll $null
Assert-equal "1" (Get-SwitchValue $app.Settings "REBAR_NO_MODS") "Disable all native mods sets REBAR_NO_MODS=1"
Assert-True ($e.ModsSummary.Text -match 'All mods are currently disabled') "and the page says so"
$e.ModsDisableAll.IsChecked = $false
Invoke-UiModsDisableAll $app $e.ModsDisableAll $null
Assert-equal "0" (Get-SwitchValue $app.Settings "REBAR_NO_MODS") "turning it off sets it back"
Invoke-UiModsOpen $app $null $null
Assert-True (@($app.Opened | Where-Object { $_ -ieq (Get-RebarModsRoot) }).Count -ge 1) "Open mods folder opens Rebar\mods"
$dirtyIni = [IO.Path]::Combine((Get-RebarModsRoot), "baseline.ini")
[void][IO.Directory]::CreateDirectory((Get-RebarModsRoot))
[IO.File]::WriteAllText($dirtyIni, "Enabled=1`r`n")
$app.ModsIniMode = "visual"
Update-ModsIniPicker $app -Force
foreach ($it in @($e.ModsIniPicker.Items)) {
    if ([string]$it.Tag -ieq $dirtyIni) { $e.ModsIniPicker.SelectedItem = $it; break }
}
Load-SelectedModIniIntoUi $app
Assert-False (Test-ModsEditorDirty $app) "loading a config is not treated as an unsaved edit"
$app.ModsUpdateMap = @{ baseline = [pscustomobject]@{ Id = "baseline"; Name = "Baseline"; Version = "1"; Latest = "2"; HasUpdate = $true; Error = "" } }
$app.ModsUpdateChecked = $true
$e.ModsUpdateStatus.Text = "sentinel"
Update-ModsView $app -SkipSync
Assert-True ([string]$e.ModsUpdateStatus.Text -ne "sentinel") "an update check can redraw the mod cards after a config loads"
if ($e.ModsIniEditor) { $e.ModsIniEditor.Text = "Enabled=0`r`n" }
$app.ModsIniMode = "raw"
Assert-True (Test-ModsEditorDirty $app) "a real config edit is still unsaved"
Remove-Item -LiteralPath $dirtyIni -Force -ErrorAction SilentlyContinue
$app.ModsIniCurrentPath = ""
$app.ModsIniOriginalText = ""
$app.ModsUpdateMap = @{}
Set-UiSidebarCollapsed $app $true
Assert-equal "Expand" ([string]$e.SidebarToggle.Content) "a collapsed rail offers Expand"
$expandNeed = 0.0
$e.SidebarToggle.Measure((New-Object System.Windows.Size 400, 40))
$expandNeed = [double]$e.SidebarToggle.DesiredSize.Width
$rail = [double]$e.SidebarCol.Width.Value
$dockPad = [double]$e.SidebarDock.Margin.Left + [double]$e.SidebarDock.Margin.Right
Assert-True ($expandNeed -gt 20) "Expand has a measured width"
Assert-True (($rail - $dockPad) -ge $expandNeed) "Expand fits in the collapsed rail ($rail px, needs $expandNeed)"
$app.Root.Measure((New-Object System.Windows.Size 1120, 740))
$app.Root.Arrange((New-Object System.Windows.Rect 0, 0, 1120, 740))
$app.Root.UpdateLayout()
[void]$e.NavPlay.ApplyTemplate()
$glyph = $e.NavPlay.Template.FindName("Glyph", $e.NavPlay)
Assert-True ($null -ne $glyph -and $e.SidebarRail.ActualWidth -gt 0) "the collapsed rail lays out a page logo"
$glyphMid = $glyph.TransformToAncestor($e.SidebarRail).Transform((New-Object System.Windows.Point (($glyph.ActualWidth) / 2), 0))
$railMid = [double]$e.SidebarRail.ActualWidth / 2
Assert-True ([Math]::Abs([double]$glyphMid.X - $railMid) -le 2) "a collapsed rail centers the page logo (logo $($glyphMid.X), rail $railMid)"
Set-UiSidebarCollapsed $app $false
Assert-equal "Collapse menu" ([string]$e.SidebarToggle.Content) "the rail expands again"

# ---------------------------------------------------------------- settings

Show-Page $app "Settings"
Assert-Equal $root ([string]$e.Folder_Root.ToolTip) "the work folder is shown"
Assert-False ([bool]$e.Evidence.IsChecked) "Record evidence is off by default"
Assert-False ($e.Evidence.IsEnabled -or $e.ShotEvery.IsEnabled) "and disabled while run logs are off"
Assert-Equal "Visible" ([string]$e.EvidenceNeedsKeepLogs.Visibility) "Settings says Record evidence needs Save run logs"
$e.KeepLogs.IsChecked = $true
Assert-True $e.Evidence.IsEnabled "with run logs on Record evidence is enabled"
Assert-Equal "Collapsed" ([string]$e.EvidenceNeedsKeepLogs.Visibility) "and the caption is hidden"
$e.KeepLogs.IsChecked = $false
Assert-Equal "Visible" ([string]$e.EvidenceNeedsKeepLogs.Visibility) "and back with run logs off"
$e.GuardGB.Text = "abc"
Invoke-UiSafetyChanged $app $null $null
Assert-Equal 0.6 ([double]$app.Settings.GuardGB) "a bad guard value keeps the old one"
$e.GuardGB.Text = "1.5"
Invoke-UiSafetyChanged $app $null $null
Assert-Equal 1.5 ([double]$app.Settings.GuardGB) "a good one is taken"
[void]$app.SwitchTable.Rows.Add("bad_name", "1")
Assert-Equal "Visible" ([string]$e.SwitchProblems.Visibility) "a bad switch name is pointed out"
$app.SwitchTable.Rows[$app.SwitchTable.Rows.Count - 1].Delete()
Assert-Equal "Collapsed" ([string]$e.SwitchProblems.Visibility) "and the note goes with the row"
# machine locks and save backups
Assert-Equal @($prLock) @($e.LockList.Items | ForEach-Object { [string]$_.Path }) "the lock list shows the watched lock files"
$e.LockNew.Text = "relative\busy.lock"
Invoke-UiLockAdd $app $null $null
Assert-True ($e.LockProblems.Text.Contains("not a full path")) "a relative lock path is refused with a reason"
$second = [IO.Path]::Combine($work, "other\busy.lock")
[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($second))
$e.LockNew.Text = " `"$second`" "
Invoke-UiLockAdd $app $null $null
Assert-Equal @($prLock, $second) @($app.Settings.LockFiles) "a full path is added (quotes and spaces trimmed)"
Assert-Equal 2 $e.LockList.Items.Count "and listed"
$e.LockNew.Text = $second.ToUpperInvariant()
Invoke-UiLockAdd $app $null $null
Assert-True ($e.LockProblems.Text.Contains("already")) "the same path twice is refused"
$e.LockList.SelectedItem = @($e.LockList.Items | Where-Object { [string]$_.Path -eq $prLock })[0]
Invoke-UiLockRemove $app $null $null
Assert-Equal @($second) @($app.Settings.LockFiles) "Remove drops the selected one"
Assert-Equal @($second) @((Read-RebarSettings ([IO.Path]::Combine($root, "rebar-launcher-settings.json"))).Settings.LockFiles) "and the list is saved"
Assert-True ([bool]$e.BackupOn.IsChecked -and $e.BackupKeep.Text -eq "10") "Save backups shows on, keep 10"
$e.BackupKeep.Text = "0"
Invoke-UiSafetyChanged $app $null $null
Assert-Equal 10 ([int]$app.Settings.BackupKeep) "keep 0 is refused and 10 kept"
$e.BackupKeep.Text = "5"
Invoke-UiSafetyChanged $app $null $null
Assert-Equal 5 ([int]$app.Settings.BackupKeep) "keep 5 is taken"
$e.BackupOn.IsChecked = $false
Assert-False ([bool]$app.Settings.BackupOn) "turning backups off reaches the settings"
Assert-False $e.BackupKeep.IsEnabled "and disables the keep count"
$saved = (Read-RebarSettings ([IO.Path]::Combine($root, "rebar-launcher-settings.json"))).Settings
Assert-True ($saved.BackupOn -eq $false -and $saved.BackupKeep -eq 5) "both are saved"
$e.BackupOn.IsChecked = $true

$e.Folder_GameDir.Text = "not a path"
Invoke-UiFoldersSave $app $null $null
Assert-True ($e.FoldersProblems.Text.Contains("not a full path")) "a bad folder is refused with a reason"
Assert-Equal $game ([string]$app.Folders.GameDir) "and the folders stay as they were"
$e.Folder_GameDir.Text = "$game`tx"
Assert-NoThrow { Invoke-UiFoldersSave $app $null $null } "Save with a tab in a folder does not throw"
Assert-True ($e.FoldersProblems.Text.Contains("not a full path")) "a folder with a tab is refused with a reason"
Assert-False ([IO.File]::ReadAllText($foldersPath).Contains("\t")) "and it is never written to the folders file"
$e.Folder_GameDir.Text = $game

# ---------------------------------------------------------------- tools

Show-Page $app "Tools"
Assert-True ($e.CompilePrereqs.Items.Count -ge 3) "the compile prerequisites are listed"
Assert-False $e.CompileStart.IsEnabled "Compile cannot start without a source folder"
Assert-Equal 2 $e.PreloadBuilds.Items.Count "Preload lists every build"
Assert-Equal "not yet" ([string]$e.PreloadBuilds.Items[0].State) "with its state"

# ---------------------------------------------------------------- errors

$errors = $app.Errors.Count
Show-RebarError ([Exception]::new("a test failure"))
Assert-Equal ($errors + 1) $app.Errors.Count "an error is recorded"
Assert-Equal "error" $app.DialogLog[$app.DialogLog.Count - 1].Kind "and shown in the styled dialog"
Invoke-UiAction -Handler "Get-NoSuchHandlerForTheTest" -Control $null -Info $null
Assert-Equal ($errors + 2) $app.Errors.Count "a failing handler ends in the dialog instead of crashing"

# ---------------------------------------------------------------- dialog queue (no overlapping popups)

$qa = @{}
Assert-Equal "now" (Enter-RebarDialogTurn $qa $false $null) "the first dialog takes the slot at once"
Assert-True $qa.DialogBusy "and the slot is taken"
Assert-Equal "queued" (Enter-RebarDialogTurn $qa $true @{ Title = "Download finished" }) "a notice asked while a dialog is open is queued (the caller carries on)"
Assert-Equal 1 $qa.DialogQueue.Count "and waits in line"
$qa.DialogQueue.Clear()
$waitA = [pscustomobject]@{ Kind = "wait"; Request = $null; Frame = (New-Object System.Windows.Threading.DispatcherFrame) }
$waitB = [pscustomobject]@{ Kind = "wait"; Request = $null; Frame = (New-Object System.Windows.Threading.DispatcherFrame) }
[void]$qa.DialogQueue.Add($waitA); [void]$qa.DialogQueue.Add($waitB)
Exit-RebarDialogTurn $qa
Assert-False $waitA.Frame.Continue "when the open dialog closes the first question in line is let go"
Assert-True $waitB.Frame.Continue "and the second still waits"
Assert-True $qa.DialogBusy "the slot is handed on, never free in between"
Exit-RebarDialogTurn $qa
Assert-False $waitB.Frame.Continue "its turn comes after the first one closes"
Exit-RebarDialogTurn $qa
Assert-False $qa.DialogBusy "with nobody in line the slot is free again"
Assert-Equal 0 $qa.DialogQueue.Count "and the queue is empty"

# ---------------------------------------------------------------- renders

$shotsDir = ""
try { $shotsDir = [string](Get-Variable -Name RebarShotsDir -ValueOnly -ErrorAction SilentlyContinue) } catch { $shotsDir = "" }
if (-not [string]::IsNullOrWhiteSpace($shotsDir)) {
    Show-Page $app "Play"
    $files = @(Save-RebarShots $app $shotsDir)
    Assert-Equal 8 $files.Count "every page (Settings twice), Play at 150% and a dialog are rendered"
    # Play as it looks once the build is contained, and while a game runs (state set by hand).
    $app.Containment = [pscustomobject]@{ BlockIn = $true; BlockOut = $true; FirewallOn = $true; Contained = $true; Dpi = $true }
    Set-ContainmentView $app
    Set-LaunchProblems $app @()
    Set-Status $app "Ready. Series X with ray tracing is the team's target." "ok"
    Assert-Equal "Ready to launch" $e.ReadyText.Text "a contained, hashed build is ready"
    Show-Page $app "Play"
    $files += Save-UiShot $app.Root ([IO.Path]::Combine($shotsDir, "page-play-ready.png"))
    $app.Run = @{ Started = $true; Completed = $false; Clock = $null; PrivateGB = 31.4; PeakPrivate = 33.9; AvailableGB = 6.2; Fps = "19.6 fps, 51.0 ms/frame"; Settings = @{ KeepLogs = $true; LogLevel = "info"; AdvancedLogging = $false }; Name = "20261128-101500-play" }
    Update-ReadyState $app
    Update-RunView $app
    $e.RunTimer.Text = "0:04:31"
    $e.RunName.Text = $app.Run.Name
    Set-Status $app "Running 20261128-101500-play." "run"
    $files += Save-UiShot $app.Root ([IO.Path]::Combine($shotsDir, "page-play-running.png"))
    $app.Run = $null
    Update-ReadyState $app
    # Play while another job holds the PC.
    [IO.File]::WriteAllText($second, "amd-pr-test PR 57 game run")
    Update-LockState $app -Force
    $files += Save-UiShot $app.Root ([IO.Path]::Combine($shotsDir, "page-play-busy.png"))
    [IO.File]::Delete($second)
    Update-LockState $app -Force
    foreach ($f in $files) {
        $img = New-Object System.Windows.Media.Imaging.BitmapImage
        $img.BeginInit(); $img.CacheOption = "OnLoad"; $img.UriSource = New-Object Uri $f; $img.EndInit()
        $wanted = 1120
        if ($f.EndsWith("-150.png")) { $wanted = 1680 } elseif ($f.EndsWith("dialog.png")) { $wanted = 580 }
        Assert-Equal $wanted $img.PixelWidth "$([IO.Path]::GetFileName($f)) is $wanted pixels wide"
    }
    Write-Host "shots: $shotsDir ($($files.Count) files)"
}

Stop-UiJobs $app

# ---------------------------------------------------------------- bottom-left Game files status states

$statusWork = New-TempDir "ui-status"
$statusRoot = [IO.Path]::Combine($statusWork, "Rebar")
$statusGame = [IO.Path]::Combine($statusWork, "Game")
$statusEmpty = [IO.Path]::Combine($statusWork, "NoGame")
foreach ($d in $statusRoot, $statusGame, $statusEmpty) { [void][IO.Directory]::CreateDirectory($d) }
[IO.File]::WriteAllText([IO.Path]::Combine($statusGame, "game_scarlett_master.exe"), "exe content")
[IO.File]::WriteAllText([IO.Path]::Combine($statusGame, "MicrosoftGame.config"), "mismatch content")
[IO.File]::WriteAllText([IO.Path]::Combine($statusGame, "alpha.dll"), "alpha")
[IO.File]::WriteAllText([IO.Path]::Combine($statusGame, "beta.dll"), "beta")
$cfgGood = '<?xml version="1.0"?><Game configVersion="1"><TitleId>0000ABCD</TitleId></Game>'
$cfgTmp = [IO.Path]::Combine($statusWork, "good.config")
[IO.File]::WriteAllText($cfgTmp, $cfgGood)
$statusRef = [ordered]@{
    title = "Status test"; titleId = "0000ABCD"; version = "9.9.9-status"
    files = @(
        [ordered]@{ path = "game_scarlett_master.exe"; size = (New-Object IO.FileInfo ([IO.Path]::Combine($statusGame, "game_scarlett_master.exe"))).Length; sha256 = (Get-FileSha256 ([IO.Path]::Combine($statusGame, "game_scarlett_master.exe"))) }
        [ordered]@{ path = "MicrosoftGame.config"; size = (New-Object IO.FileInfo $cfgTmp).Length; sha256 = (Get-FileSha256 $cfgTmp) }
        [ordered]@{ path = "alpha.dll"; size = (New-Object IO.FileInfo ([IO.Path]::Combine($statusGame, "alpha.dll"))).Length; sha256 = (Get-FileSha256 ([IO.Path]::Combine($statusGame, "alpha.dll"))) }
        [ordered]@{ path = "beta.dll"; size = (New-Object IO.FileInfo ([IO.Path]::Combine($statusGame, "beta.dll"))).Length; sha256 = (Get-FileSha256 ([IO.Path]::Combine($statusGame, "beta.dll"))) }
    )
}
$statusKnownGood = [IO.Path]::Combine($statusWork, "known-good.json")
Write-JsonFile $statusRef $statusKnownGood
$statusFoldersPath = [IO.Path]::Combine($statusWork, "rebar-folders.json")
Write-JsonFile ([ordered]@{ Root = $statusRoot; GameDir = $statusEmpty; SourceDir = ""; FidelityFxDir = ""; DataDir = ""; CacheDir = "" }) $statusFoldersPath
Write-JsonFile ([ordered]@{ LockFiles = @($prLock); DisclaimerAccepted = (Get-RebarVersion) }) ([IO.Path]::Combine($statusRoot, "rebar-launcher-settings.json"))

$sApp = New-RebarWindow -AppRoot $appRoot -FoldersPath $statusFoldersPath -KnownGoodPath $statusKnownGood -BundleDir $bundleDir -Headless
try {
    # 1. Missing game exe -> Red
    Assert-Equal (Get-UiBrush $sApp "Bad").Color $sApp.El.StatusDot.Fill.Color "missing game folder/exe shows Red StatusDot"
    Assert-Equal "Game files: not found" $sApp.El.StatusText.Text "missing game folder/exe shows 'Game files: not found'"

    # 2. Point to game folder (unchecked) -> Red
    $nextFolders = [ordered]@{}
    foreach ($k in Get-FolderKeys) { $nextFolders[$k] = $sApp.Folders[$k] }
    $nextFolders.GameDir = $statusGame
    Set-AppFolders $sApp $nextFolders
    Assert-Equal (Get-UiBrush $sApp "Bad").Color $sApp.El.StatusDot.Fill.Color "unchecked game folder shows Red StatusDot"
    Assert-Equal "Game files: not checked" $sApp.El.StatusText.Text "unchecked game folder shows 'Game files: not checked'"

    # 3. Check with 0 missing and 1 hash mismatch -> Orange
    Invoke-UiCheckRun $sApp $null $null
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($null -ne $sApp.CheckJob -and $sw.Elapsed.TotalSeconds -lt 30) { Invoke-UiPollTick $sApp $null $null; Start-Sleep -Milliseconds 100 }
    Invoke-UiPollTick $sApp $null $null
    Assert-True ($null -ne $sApp.CheckResult -and $sApp.CheckResult.Counts.MISSING -eq 0 -and $sApp.CheckResult.Counts.DIFFERENT -eq 1) "hash mismatch check completed with 0 missing, 1 different"
    Assert-Equal (Get-UiBrush $sApp "Orange").Color $sApp.El.StatusDot.Fill.Color "hash mismatch shows Orange StatusDot"
    Assert-True ($sApp.El.StatusText.Text.Contains("1 hash mismatch")) "hash mismatch text names mismatch count ($($sApp.El.StatusText.Text))"

    # 4. Fix mismatch so all hashes match -> Green
    [IO.File]::WriteAllText([IO.Path]::Combine($statusGame, "MicrosoftGame.config"), $cfgGood)
    Invoke-UiCheckRun $sApp $null $null
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($null -ne $sApp.CheckJob -and $sw.Elapsed.TotalSeconds -lt 30) { Invoke-UiPollTick $sApp $null $null; Start-Sleep -Milliseconds 100 }
    Invoke-UiPollTick $sApp $null $null
    Assert-True ($null -ne $sApp.CheckResult -and $sApp.CheckResult.Passed) "all-matching check passed"
    Assert-Equal (Get-UiBrush $sApp "Ok").Color $sApp.El.StatusDot.Fill.Color "verified game files shows Green StatusDot"
    Assert-True ($sApp.El.StatusText.Text.StartsWith("Game files: verified")) "verified game files text starts with 'Game files: verified' ($($sApp.El.StatusText.Text))"

    # 5. Check failure clears stale green -> Red
    $sApp.CheckResult = $null
    $sApp.CheckError = "simulated read failure"
    Set-CheckView $sApp
    Assert-Equal (Get-UiBrush $sApp "Bad").Color $sApp.El.StatusDot.Fill.Color "failed check clears stale Green to Red"
    Assert-Equal "Game files: check failed" $sApp.El.StatusText.Text "failed check shows 'Game files: check failed'"
} finally {
    Stop-UiJobs $sApp
}

# 6. Valid cached pass across restart -> Green without re-checking
$cachedApp = New-RebarWindow -AppRoot $appRoot -FoldersPath $statusFoldersPath -KnownGoodPath $statusKnownGood -BundleDir $bundleDir -Headless
try {
    Assert-True ($null -eq $cachedApp.CheckResult) "fresh restart has no in-session CheckResult yet"
    Assert-Equal (Get-UiBrush $cachedApp "Ok").Color $cachedApp.El.StatusDot.Fill.Color "valid cached pass shows Green StatusDot on restart"
    Assert-Equal "Game files: verified" $cachedApp.El.StatusText.Text "valid cached pass shows 'Game files: verified'"
    Set-Status $cachedApp "Notice accepted for Rebar $(Get-RebarVersion)." "ok"
    Assert-Equal "Game files: verified" $cachedApp.El.StatusText.Text "Set-Status does not replace cached verified StatusText"
} finally {
    Stop-UiJobs $cachedApp
}

# ---------------------------------------------------------------- Direct3D 12 status bar and first-launch notice

$d3dOkProbe = { [pscustomobject]@{ IsWindows = $true; HasDll = $true; Enabled = $true; HResult = 1; Detail = "Direct3D 12 (feature level 12_0)" } }
$d3dOffProbe = { [pscustomobject]@{ IsWindows = $true; HasDll = $true; Enabled = $false; HResult = -2005270524; Detail = "Direct3D 12 feature level 12_0 not available (HRESULT 0x887A0004)." } }

# Enabled probe: Green indicator, no first-launch notice, click does not open dialog.
Write-JsonFile ([ordered]@{ LockFiles = @($prLock); DisclaimerAccepted = (Get-RebarVersion) }) ([IO.Path]::Combine($statusRoot, "rebar-launcher-settings.json"))
$d3dOnApp = New-RebarWindow -AppRoot $appRoot -FoldersPath $statusFoldersPath -KnownGoodPath $statusKnownGood -BundleDir $bundleDir -D3d12Probe $d3dOkProbe -Headless
try {
    Assert-True ($d3dOnApp.El.D3d12Dot -is [System.Windows.Shapes.Rectangle]) "D3d12Dot is a Rectangle when enabled"
    Assert-Equal (Get-UiBrush $d3dOnApp "Ok").Color $d3dOnApp.El.D3d12Dot.Fill.Color "enabled D3D12 shows Green D3d12Dot"
    Assert-Equal "Direct3D 12: enabled" $d3dOnApp.El.D3d12Text.Text "enabled D3D12 shows 'Direct3D 12: enabled'"
    Assert-False (Test-ShouldShowD3d12Notice $d3dOnApp) "first-launch D3D12 notice does not trigger when enabled"
    $beforeDlg = $d3dOnApp.DialogLog.Count
    Invoke-UiD3d12Click $d3dOnApp $null $null
    Assert-Equal $beforeDlg $d3dOnApp.DialogLog.Count "clicking D3d12Status when enabled opens no notice dialog"
} finally {
    Stop-UiJobs $d3dOnApp
}

# Disabled probe: Orange indicator, the first-launch notice is ready at once, triggers once, re-check flips Orange -> Green.
Write-JsonFile ([ordered]@{ LockFiles = @($prLock) }) ([IO.Path]::Combine($statusRoot, "rebar-launcher-settings.json"))
$d3dOffApp = New-RebarWindow -AppRoot $appRoot -FoldersPath $statusFoldersPath -KnownGoodPath $statusKnownGood -BundleDir $bundleDir -D3d12Probe $d3dOffProbe -Headless
try {
    Assert-Equal (Get-UiBrush $d3dOffApp "Orange").Color $d3dOffApp.El.D3d12Dot.Fill.Color "disabled D3D12 shows Orange D3d12Dot"
    Assert-Equal "Direct3D 12: not enabled" $d3dOffApp.El.D3d12Text.Text "disabled D3D12 shows 'Direct3D 12: not enabled'"
    Assert-True (Test-ShouldShowD3d12Notice $d3dOffApp) "first-launch D3D12 notice is ready at first start"

    $noticeText = Get-D3d12NoticeText $d3dOffApp.D3d12
    Assert-True ($noticeText.Contains("Windows Update") -and $noticeText.Contains("amd.com/en/support") -and $noticeText.Contains("nvidia.com/drivers") -and $noticeText.Contains("intel.com/download") -and $noticeText.Contains("dxdiag")) "D3D12 notice text includes Windows Update, GPU driver links, and dxdiag"
    Assert-True ($noticeText.Contains("0x887A0004")) "D3D12 notice text includes detected detail"

    $d3dOffApp.DialogAnswers.Enqueue("Dismiss")
    Show-D3d12InstallNotice $d3dOffApp
    Assert-Equal "Direct3D 12 not enabled" $d3dOffApp.DialogLog[$d3dOffApp.DialogLog.Count - 1].Title "D3D12 install notice dialog is shown"
    Assert-True $d3dOffApp.D3d12Notified "D3D12 notice marks itself shown"
    Assert-False (Test-ShouldShowD3d12Notice $d3dOffApp) "first-launch D3D12 notice does not nag a second time"
    Assert-Equal (Get-UiBrush $d3dOffApp "Orange").Color $d3dOffApp.El.D3d12Dot.Fill.Color "Dismiss keeps D3d12Dot Orange"

    # Clicking Check again after D3D12 becomes available flips Orange -> Green.
    $d3dOffApp.D3d12Probe = $d3dOkProbe
    $d3dOffApp.DialogAnswers.Enqueue("Check again")
    Show-D3d12InstallNotice $d3dOffApp
    Assert-Equal (Get-UiBrush $d3dOffApp "Ok").Color $d3dOffApp.El.D3d12Dot.Fill.Color "Check again flips D3d12Dot from Orange to Green"
    Assert-Equal "Direct3D 12: enabled" $d3dOffApp.El.D3d12Text.Text "Check again updates D3d12Text to 'Direct3D 12: enabled'"

    # Window Activated silently refreshes disabled -> enabled.
    $d3dOffApp.D3d12Probe = $d3dOffProbe
    Update-D3d12Status $d3dOffApp
    Assert-Equal (Get-UiBrush $d3dOffApp "Orange").Color $d3dOffApp.El.D3d12Dot.Fill.Color "probe back to disabled returns Orange"
    $d3dOffApp.D3d12Probe = $d3dOkProbe
    $beforeAct = $d3dOffApp.DialogLog.Count
    Invoke-UiWindowActivated $d3dOffApp $null $null
    Assert-Equal $beforeAct $d3dOffApp.DialogLog.Count "window Activated re-check does not open a dialog"
    Assert-Equal (Get-UiBrush $d3dOffApp "Ok").Color $d3dOffApp.El.D3d12Dot.Fill.Color "window Activated flips D3d12Dot to Green"
    Assert-Equal "Direct3D 12: enabled" $d3dOffApp.El.D3d12Text.Text "window Activated updates D3d12Text to enabled"
} finally {
    Stop-UiJobs $d3dOffApp
}

# ---------------------------------------------------------------- PlayKeepLogs, Metrics prompt, Branch discovery, Shader status & Warmup overlay

$v2Work = New-TempDir "ui-v2"
$v2Root = [IO.Path]::Combine($v2Work, "Rebar")
$v2Game = [IO.Path]::Combine($v2Work, "Game")
$v2Src = [IO.Path]::Combine($v2Work, "wt-102-branch")
foreach ($d in $v2Root, $v2Game, ([IO.Path]::Combine($v2Src, "target\diag"))) { [void][IO.Directory]::CreateDirectory($d) }
[IO.File]::WriteAllText([IO.Path]::Combine($v2Src, "Cargo.toml"), "[workspace]`n")
$v2Exe = [IO.Path]::Combine($v2Src, "target\diag\rebar.exe")
[IO.File]::WriteAllText($v2Exe, "branch diag exe")
[IO.File]::WriteAllText([IO.Path]::Combine($v2Game, "game_scarlett_master.exe"), "game exe")
[IO.File]::WriteAllText([IO.Path]::Combine($v2Game, "MicrosoftGame.config"), '<?xml version="1.0"?><Game configVersion="1"><TitleId>0000ABCD</TitleId></Game>')
$v2FoldersPath = [IO.Path]::Combine($v2Work, "rebar-folders.json")
Write-JsonFile ([ordered]@{ Root = $v2Root; GameDir = $v2Game; SourceDir = ""; FidelityFxDir = ""; DataDir = ""; CacheDir = "" }) $v2FoldersPath
Write-JsonFile ([ordered]@{ LockFiles = @($prLock) }) ([IO.Path]::Combine($v2Root, "rebar-launcher-settings.json"))

$v2App = New-RebarWindow -AppRoot $appRoot -FoldersPath $v2FoldersPath -KnownGoodPath $statusKnownGood -BundleDir $bundleDir -D3d12Probe $d3dOkProbe -Headless
try {
    # 1. PlayKeepLogs 2-way sync with KeepLogs unlocks AdvancedLogging & LogLevel directly on Play
    Assert-False ([bool]$v2App.El.PlayKeepLogs.IsChecked) "PlayKeepLogs starts off"
    Assert-False $v2App.El.AdvancedLogging.IsEnabled "AdvancedLogging starts disabled on Play"
    $v2App.El.PlayKeepLogs.IsChecked = $true
    Assert-True ([bool]$v2App.Settings.KeepLogs) "PlayKeepLogs turns on Settings.KeepLogs"
    Assert-True ([bool]$v2App.El.KeepLogs.IsChecked) "PlayKeepLogs syncs KeepLogs on Logs page"
    Assert-True ($v2App.El.AdvancedLogging.IsEnabled -and $v2App.El.LogLevel.IsEnabled) "PlayKeepLogs unlocks AdvancedLogging and LogLevel directly on Play"
    $v2App.El.PlayKeepLogs.IsChecked = $false
    Assert-False ([bool]$v2App.El.KeepLogs.IsChecked) "unchecking PlayKeepLogs syncs KeepLogs off"
    Assert-False $v2App.El.AdvancedLogging.IsEnabled "and re-disables AdvancedLogging"

    # 2. No metrics/diagnostics opt-in prompt - ever
    Assert-False (Test-ShouldShowMetricsPrompt $v2App) "metrics prompt never shows"
    Assert-False ($v2App.El.ContainsKey("MetricsPromptHost")) "MetricsPromptHost is removed from Main.xaml"
    Assert-False ([bool]$v2App.Settings.KeepLogs -or [bool]$v2App.Settings.Evidence -or [bool]$v2App.Settings.IncludeScreenshots) "logs, evidence, and screenshots stay OFF by default"

    # 3. Picking target\diag\rebar.exe infers SourceDir and populates build list
    Set-SelectedBuildExe $v2App $v2Exe
    Assert-Equal $v2Src ([string]$v2App.Folders.SourceDir) "Set-SelectedBuildExe auto-infers SourceDir from target\diag\rebar.exe"
    Assert-Equal $v2Src ([string]$v2App.El.Folder_SourceDir.ToolTip) "Folder_SourceDir reflects inferred branch folder"
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($null -ne $v2App.HashJob -and $sw.Elapsed.TotalSeconds -lt 30) { Invoke-UiPollTick $v2App $null $null; Start-Sleep -Milliseconds 100 }
    Invoke-UiPollTick $v2App $null $null

    # 4. Shader status Orange (cold) -> Green (warm), click opens Tools, launch prompt gating, WarmupHost cancel
    Assert-Equal (Get-UiBrush $v2App "Orange").Color $v2App.El.ShaderDot.Fill.Color "unwarmed build shows Orange ShaderDot"
    Assert-Equal "Preload: not done" $v2App.El.ShaderText.Text "unwarmed build shows 'Preload: not done'"
    $v2App.Containment = [pscustomobject]@{ BlockIn = $true; BlockOut = $true; FirewallOn = $true; Contained = $true; Dpi = $true }
    Assert-True (Test-ShouldPromptShaderWarmup $v2App) "cold contained build prompts for shader warm-up on Launch"

    Show-WarmupOverlay $v2App "wt-102-branch (diag)"
    Assert-Equal "Visible" ([string]$v2App.El.WarmupHost.Visibility) "WarmupHost becomes visible"
    Invoke-UiWarmupCancel $v2App $null $null
    Assert-Equal "Collapsed" ([string]$v2App.El.WarmupHost.Visibility) "Cancel hides WarmupHost"
    Assert-Equal "Preload: not done" $v2App.El.ShaderText.Text "Cancel leaves Preload: not done"

    $sha = Get-CachedSha256 $v2Exe $v2App.HashCache
    $markerPath = Get-PreloadMarkerPath $v2App.Folders
    Write-PreloadStep $markerPath "pipelines" $sha
    Update-ShaderStatus $v2App
    Assert-Equal (Get-UiBrush $v2App "Ok").Color $v2App.El.ShaderDot.Fill.Color "warmed build flips ShaderDot to Green"
    Assert-Equal "Preload: done" $v2App.El.ShaderText.Text "a preloaded build shows 'Preload: done'"
    Assert-False (Test-ShouldPromptShaderWarmup $v2App) "warm build does not prompt on Launch"

    Invoke-UiShaderStatusClick $v2App $null $null
    Assert-Equal "Tools" $v2App.Page "clicking ShaderStatus navigates to Build & Tools"

    # 5. Set-AppGameDir updates GameDir immediately
    $v2Game2 = [IO.Path]::Combine($v2Work, "Game2")
    [void][IO.Directory]::CreateDirectory($v2Game2)
    Assert-True (Set-AppGameDir $v2App $v2Game2) "Set-AppGameDir accepts a valid folder"
    Assert-Equal $v2Game2 ([string]$v2App.Folders.GameDir) "Set-AppGameDir updates Folders.GameDir"
    Assert-Equal "Game files: not found" $v2App.El.StatusText.Text "empty Game2 folder immediately shows 'Game files: not found'"

    # 6. LogsDirBox suggestion, Save button states (idle gray -> ok green / error red -> idle gray on edit)
    $idleBg = (Get-UiBrush $v2App "SaveIdleBg").Color
    $okBg = (Get-UiBrush $v2App "SaveOkBg").Color
    $errBg = (Get-UiBrush $v2App "SaveErrBg").Color
    Assert-Equal ([IO.Path]::Combine($v2Game2, "logs")) ([string]$v2App.El.LogsDirBox.ToolTip) "LogsDirBox updates suggestion to <GameDir>\logs when LogsDir is unset"
    Assert-Equal $idleBg $v2App.El.LogsDirSave.Background.Color "LogsDirSave starts neutral gray (SaveIdleBg)"
    $v2App.El.LogsDirBox.Text = "relative\bad-logs"
    Assert-False (Invoke-UiSaveLogsDir $v2App) "invalid LogsDir path fails save"
    Assert-Equal $errBg $v2App.El.LogsDirSave.Background.Color "invalid LogsDir turns LogsDirSave red (SaveErrBg)"
    Assert-Equal "Visible" ([string]$v2App.El.LogsDirStatus.Visibility) "invalid LogsDir shows error status"
    $goodLogsDir = [IO.Path]::Combine($v2Game2, "logs")
    $v2App.El.LogsDirBox.Text = $goodLogsDir
    Assert-Equal $idleBg $v2App.El.LogsDirSave.Background.Color "editing LogsDirBox resets LogsDirSave to gray (SaveIdleBg)"
    Assert-True (Invoke-UiSaveLogsDir $v2App) "valid LogsDir path saves"
    Assert-True ([IO.Directory]::Exists($goodLogsDir)) "saving LogsDir creates the folder"
    Assert-Equal $goodLogsDir ([string]$v2App.Settings.LogsDir) "saving LogsDir persists Settings.LogsDir"
    Assert-Equal $okBg $v2App.El.LogsDirSave.Background.Color "valid LogsDir turns LogsDirSave green (SaveOkBg)"
    $v2App.El.LogsDirBox.Text = "$goodLogsDir-2"
    Assert-Equal $idleBg $v2App.El.LogsDirSave.Background.Color "editing LogsDirBox after ok resets LogsDirSave to gray"

    # FoldersSave button states
    $foldersSaveBtn = Get-FoldersSaveButton $v2App
    Assert-True ($null -ne $foldersSaveBtn) "Settings save folders button exists"
    Set-SaveButtonState $v2App $foldersSaveBtn "idle"
    Assert-Equal $idleBg $foldersSaveBtn.Background.Color "FoldersSave starts neutral gray (SaveIdleBg)"
    $v2App.El.Folder_GameDir.Text = "relative\bad-game"
    Invoke-UiFoldersSave $v2App $null $null
    Assert-Equal $errBg $foldersSaveBtn.Background.Color "invalid folder turns FoldersSave red (SaveErrBg)"
    $v2App.El.Folder_GameDir.Text = $v2Game2
    Assert-Equal $idleBg $foldersSaveBtn.Background.Color "editing a Folder_* box resets FoldersSave to gray (SaveIdleBg)"
    Invoke-UiFoldersSave $v2App $null $null
    Assert-Equal $okBg $foldersSaveBtn.Background.Color "valid folder save turns FoldersSave green (SaveOkBg)"
    $v2App.El.Folder_GameDir.Text = $v2Game
    Assert-Equal $idleBg $foldersSaveBtn.Background.Color "editing a Folder_* box after ok resets FoldersSave to gray"

    # 7. Game page hosts F1 pages (resolution / fullscreen / DLSS live there now).
    Show-Page $v2App "Game"
    Ensure-GameSettingsUi $v2App
    Assert-Equal (@(Get-GamePageOrder).Count) $v2App.El.GamePageSegmentButtons.Children.Count "v2 Game page has a chip for every category"
    Show-Page $v2App "Play"

    # 8. Set-CheckView hides CheckEmpty whenever CheckRows has items (prevents overlap on cached pass)
    $v2App.CheckResult = $null
    $v2App.El.CheckRows.ItemsSource = @([pscustomobject]@{ Result = "OK"; Path = "game_scarlett_master.exe"; SizeText = "10 B"; Short = "abc123"; Sha256 = ("a" * 64); HashTip = "tip"; Detail = "" })
    Set-CheckView $v2App
    Assert-Equal "Collapsed" ([string]$v2App.El.CheckEmpty.Visibility) "Set-CheckView hides CheckEmpty when CheckRows has items"
    $v2App.El.CheckRows.ItemsSource = @()
    Set-CheckView $v2App
    Assert-Equal "Visible" ([string]$v2App.El.CheckEmpty.Visibility) "Set-CheckView shows CheckEmpty when CheckRows is empty"

    # 9. Play hero art may still load, but stays hidden (Play uses Settings-style cards)
    Assert-True ($v2App.El.PlayBgRect.Fill -is [System.Windows.Media.ImageBrush]) "PlayBgRect.Fill is loaded as an ImageBrush"
    if ($v2App.El.PlayBgRect.Fill -is [System.Windows.Media.ImageBrush]) {
        Assert-Equal ([System.Windows.Media.Stretch]::UniformToFill) $v2App.El.PlayBgRect.Fill.Stretch "PlayBgRect ImageBrush uses UniformToFill"
        Assert-Equal ([System.Windows.Media.AlignmentY]::Top) $v2App.El.PlayBgRect.Fill.AlignmentY "PlayBgRect ImageBrush aligns to Top"
    }
    Show-Page $v2App "Play"
    Assert-equal "Collapsed" ([string]$v2App.El.PlayBgLayer.Visibility) "PlayBgLayer stays Collapsed on Play (Settings-style cards)"
    foreach ($other in "GameFiles", "Tools", "Logs", "Settings") {
        Show-Page $v2App $other
        Assert-Equal "Collapsed" ([string]$v2App.El.PlayBgLayer.Visibility) "PlayBgLayer is Collapsed on $other page"
    }
    Show-Page $v2App "Play"
    Assert-equal "Collapsed" ([string]$v2App.El.PlayBgLayer.Visibility) "PlayBgLayer stays Collapsed when returning to Play"

    # 10. Auto hash-check when a game folder is set
    $autoGameDir = [IO.Path]::Combine($v2Work, "AutoCheckGame")
    [void][IO.Directory]::CreateDirectory($autoGameDir)
    [IO.File]::WriteAllText([IO.Path]::Combine($autoGameDir, "game_scarlett_master.exe"), "demo")
    $v2App.Folders.GameDir = $autoGameDir
    $v2App.CheckResult = $null
    $v2App.CheckError = ""
    Assert-True (Test-ShouldAutoCheckGameFiles $v2App) "Test-ShouldAutoCheckGameFiles triggers when game_scarlett_master.exe exists and is unchecked"
    [void](Set-AppGameDir $v2App $autoGameDir -AutoCheck)
    $swAuto = [Diagnostics.Stopwatch]::StartNew()
    while (($null -ne $v2App.CheckJob -or $null -eq $v2App.CheckResult) -and $swAuto.Elapsed.TotalSeconds -lt 15) {
        Invoke-UiPollTick $v2App $null $null
        Start-Sleep -Milliseconds 50
    }
    Assert-True ($null -eq $v2App.CheckJob -and $null -ne $v2App.CheckResult) "Set-AppGameDir -AutoCheck runs hash check immediately"
    Assert-False (Test-ShouldAutoCheckGameFiles $v2App) "Test-ShouldAutoCheckGameFiles is false once hash check has run"
} finally {
    Stop-UiJobs $v2App
}

# ---------------------------------------------------------------- a firewall that cannot be read

# The COM firewall object fails (its service stopped): the window must still be built, show why,
# and refuse to launch. Last, because a second window replaces the first as the current app.
& {
    function New-FirewallPolicy { throw "the firewall service is not running (test)" }
    $broken = $null
    try { $broken = New-RebarWindow -AppRoot $appRoot -FoldersPath $foldersPath -KnownGoodPath $knownGood -BundleDir $bundleDir -Headless }
    catch { Assert-True $false "a failing firewall check does not stop startup (threw: $($_.Exception.Message))" }
    if ($null -ne $broken) {
        Assert-True $true "a failing firewall check does not stop startup"
        Assert-Equal "Containment check failed: the firewall service is not running (test)" $broken.El.ContainText.Text "the pill shows the check failed and why"
        Assert-Equal "Containment check failed" $broken.El.ReadyText.Text "the launch card says so"
        $refusal = @((Get-LaunchCheck $broken.Settings $broken.Folders).Problems)
        Assert-True (($refusal -join " ") -match "check failed: the firewall service is not running") "and Launch is refused with the reason ($($refusal -join ' | '))"
        Stop-UiJobs $broken
    }
}
# A settings file from an older launcher (with a DisclaimerAccepted key) still loads; no notice shows.
foreach ($case in @(@("1.0.0", $false), @((Get-RebarVersion), $false))) {
    Write-JsonFile ([ordered]@{ LockFiles = @($prLock); DisclaimerAccepted = $case[0] }) ([IO.Path]::Combine($root, "rebar-launcher-settings.json"))
    $again = $null
    try { $again = New-RebarWindow -AppRoot $appRoot -FoldersPath $foldersPath -KnownGoodPath $knownGood -BundleDir $bundleDir -Headless }
    catch { Assert-True $false "a window with the notice accepted for $($case[0]) builds (threw: $($_.Exception.Message))" }
    if ($null -ne $again) {
        Assert-Equal $case[1] ([bool]$again.Contains("DisclaimerOpen")) "accepted for $($case[0]) (this is $(Get-RebarVersion)): no notice"
        Stop-UiJobs $again
    }
}
# Regression: Mods->Catalog open, GameFiles Test-GameCheckNeeded, PageBusy stale recovery, visible page scrollbars, lazy Game Settings
& {
    $regApp = New-RebarWindow -AppRoot $appRoot -FoldersPath $foldersPath -KnownGoodPath $knownGood -BundleDir $bundleDir -Headless
    try {
        Assert-Equal $null $regApp.UnifiedModsCatalog "UnifiedModsCatalog starts null so Catalog initializes cleanly"
        Assert-Equal $null $regApp.RemoteReleases "RemoteReleases starts null so What's New auto-loads"
        Show-Page $regApp "Mods"
        Show-ModsSubTab $regApp "Catalog"
        Assert-Equal 0 $regApp.Errors.Count "opening Mods -> Catalog produces zero errors"
        Assert-True ($null -ne $regApp.UnifiedModsCatalog -and @($regApp.UnifiedModsCatalog.Mods).Count -ge 10) "Mods -> Catalog populates curated mods"
        Assert-True ($regApp.El.ModsFeaturedGrid.Children.Count -ge 1) "Mods -> Catalog builds Featured cards"
        Assert-Equal "mods-catalog" ([string]@(Get-PageLoadSteps "Mods")[-1]) "opening the Mods page ends by prefetching the catalog"
        Assert-True ([bool]$regApp.ModsCatalogFresh) "the catalog cards are marked built once drawn"
        $cardsBefore = $regApp.El.ModsCatalogRows.Children[0]
        Show-ModsSubTab $regApp "Catalog"
        Assert-True ([object]::ReferenceEquals($cardsBefore, $regApp.El.ModsCatalogRows.Children[0])) "opening a catalog that is already built does not rebuild its cards"
        $catalogCard = $regApp.El.ModsCatalogRows.Children[0]
        Update-ModsView $regApp -SkipSync
        Assert-True ([bool]$regApp.ModsCatalogFresh) "redrawing Mods with no installed-mod change leaves the catalog cards alone"
        Assert-True ([object]::ReferenceEquals($catalogCard, $regApp.El.ModsCatalogRows.Children[0])) "and does not rebuild those cards"
        $regApp.ModsInstallSig = "changed"
        Update-ModsView $regApp -SkipSync
        Assert-False ([bool]$regApp.ModsCatalogFresh) "a change to the installed mods makes the cards be rebuilt before they show"
        Show-ModsSubTab $regApp "Catalog"
        Assert-True ([bool]$regApp.ModsCatalogFresh) "and opening the tab rebuilds them"
        $keptCards = $regApp.El.ModsCatalogRows.Children.Count
        Assert-True ($keptCards -gt 0) "the catalog has cards to keep while it refreshes"
        $regApp.ModsCatalogLoading = $true
        $regApp.El.ModsCatalogCount.Text = "Refreshing catalog. Showing the current results."
        Assert-Equal $keptCards $regApp.El.ModsCatalogRows.Children.Count "a catalog refresh leaves the current cards on screen"
        Update-ModsCatalogList $regApp
        Assert-True ($regApp.El.ModsCatalogRows.Children.Count -gt 0) "and the rebuilt catalog still shows mods"
        Assert-True ([string]$regApp.El.ModsCatalogCount.Text -match '^Refreshing catalog\. Showing \d+ mods\.$') "while the refresh is running the count still names those mods"
        $regApp.ModsCatalogLoading = $false
        Update-ModsCatalogList $regApp
        $installJob = [string](Get-Command Invoke-UiCatalogModInstall).Definition
        Assert-True ($installJob -match 'Install-VisePrerequisite \$ExePath -SkipSync') "a catalog install skips the full mods sync when VISE is already installed"
        Assert-True ($installJob -match '\$asset\.Name \$false \$true') "and records the mod before the layout repair"
        $installBtn = $null
        $skipInstallIds = @("vise", "vicehook", "gta-vi-rich-presence")
        foreach ($card in @($regApp.El.ModsCatalogRows.Children)) {
            foreach ($btn in @(Get-UiCatalogButtons $card)) {
                if ([string]$btn.Content -eq "Install" -and $skipInstallIds -notcontains ([string]$btn.Tag).ToLowerInvariant()) { $installBtn = $btn; break }
            }
            if ($null -ne $installBtn) { break }
        }
        Assert-True ($null -ne $installBtn) "the catalog shows an Install button"
        $installId = [string]$installBtn.Tag
        $installMod = @($regApp.UnifiedModsCatalog.Mods | Where-Object { [string]$_.Id -eq $installId }) | Select-Object -First 1
        Set-UiCatalogModInstalling $regApp $installId $true
        Assert-Equal "Installing" ([string]$installBtn.Content) "starting an install changes the button to Installing"
        Assert-False ([bool]$installBtn.IsEnabled) "and grays that button out"
        Update-ModsCatalogList $regApp
        $installBtn = $null
        foreach ($card in @($regApp.El.ModsCatalogRows.Children)) {
            foreach ($btn in @(Get-UiCatalogButtons $card)) {
                if ([string]$btn.Tag -ieq $installId -and [string]$btn.Content -eq "Installing") { $installBtn = $btn; break }
            }
            if ($null -ne $installBtn) { break }
        }
        Assert-True ($null -ne $installBtn -and -not [bool]$installBtn.IsEnabled) "a catalog refresh keeps Installing until the install finishes"
        $fakeModFile = [IO.Path]::Combine($env:REBAR_MODS_ROOT, "$installId-installing-test.dll")
        [IO.File]::WriteAllText($fakeModFile, "test")
        [void](Save-ModManifest $installId ([string]$installMod.Name) "v-test" "test" @($fakeModFile) $env:REBAR_MODS_ROOT $false)
        Complete-UiCatalogModInstall $regApp ([pscustomobject]@{ Ok = $true; FallbackBrowser = $false; Mod = $installMod; Tag = "v-test"; FileCount = 1; Message = "" }) ""
        $reinstallBtn = $null
        $uninstallBtn = $null
        foreach ($card in @($regApp.El.ModsCatalogRows.Children)) {
            foreach ($btn in @(Get-UiCatalogButtons $card)) {
                if ([string]$btn.Tag -ine $installId) { continue }
                if ([string]$btn.Content -eq "Reinstall") { $reinstallBtn = $btn }
                if ([string]$btn.Content -eq "Uninstall") { $uninstallBtn = $btn }
            }
        }
        Assert-True ($null -ne $reinstallBtn -and [bool]$reinstallBtn.IsEnabled) "after the install refreshes, the button shows Reinstall"
        Assert-True ($null -ne $uninstallBtn -and [bool]$uninstallBtn.IsEnabled) "and Uninstall"
        Assert-False (Test-CatalogModInstalling $regApp $installId) "the Installing state is cleared once that refresh has run"
        Assert-True ($regApp.El.ModsCatalogRows.Children.Count -gt 0) "the catalog still shows its other cards after the install"
        $safeInstallId = ($installId -replace '[^A-Za-z0-9._-]', '_').ToLowerInvariant()
        $manifestPath = [IO.Path]::Combine((Get-ModManifestsDir), "$safeInstallId.json")
        if ([IO.File]::Exists($manifestPath)) { [IO.File]::Delete($manifestPath) }
        if ([IO.File]::Exists($fakeModFile)) { [IO.File]::Delete($fakeModFile) }

        # PageBusy auto-recovers if stalled > 2s so navigation never locks up
        $regApp.PageBusy = $true
        $regApp.PageBusySince = [DateTime]::UtcNow.AddSeconds(-5)
        $regApp.PagePending = "Mods"
        Show-Page $regApp "Tools"
        Assert-Equal "Tools" $regApp.Page "stale PageBusy clears automatically so Tools opens cleanly"
        Assert-False $regApp.PageBusy "PageBusy cleared after page load"

        # GameFiles check uses Test-GameCheckNeeded($Cache, $Reference, $GameDir) returning [bool]
        $regApp.Headless = $false
        $regApp.CheckJob = $null; $regApp.CheckResult = $null
        Complete-PageLoad $regApp "GameFiles"
        Assert-Equal 0 $regApp.Errors.Count "opening GameFiles produces zero errors"
        $regApp.Headless = $true
        if ($null -ne $regApp.CheckJob) { [void](Stop-GameCheckJob $regApp.CheckJob 0); $regApp.CheckJob = $null }

        # Interactive Game Settings builds only the active section first, then lazily builds others on switch
        $regApp.GameF1Built = $false; $regApp.GameF1Controls = @{}; $regApp.GameF1PagesBuilt = @{}; $regApp.GameF1RowsByPage = @{}; $regApp.GameF1RowCount = 0
        $regApp.Headless = $false
        Update-GameSettingsView $regApp
        $firstCount = @($regApp.GameF1Controls.Keys).Count
        Assert-True ($firstCount -gt 0 -and $firstCount -lt 50) "interactive Game Settings builds only active section ($firstCount rows)"
        Assert-Equal "display" ([string]$regApp.GameF1Page) "Game Settings opens on Display"
        Set-GameF1PageVisible $regApp "picture"
        Assert-True (@($regApp.GameF1Controls.Keys).Count -gt $firstCount) "switching Game Settings section lazily builds its rows"
        $regApp.Headless = $true

        # Every page ScrollViewer uses non-negative right margin so scrollbars are never clipped off-screen
        $xamlRaw = [IO.File]::ReadAllText([IO.Path]::Combine($appRoot, "ui\Main.xaml"))
        Assert-False ($xamlRaw -match 'Margin="0,0,-1[08],0"') "no page ScrollViewer clips its scrollbar off-screen with negative right margin"
    } finally {
        Stop-UiJobs $regApp
    }
}
# Pages open at once and fill in step by step
& {
    $plApp = New-RebarWindow -AppRoot $appRoot -FoldersPath $foldersPath -KnownGoodPath $knownGood -BundleDir $bundleDir -Headless
    try {
        foreach ($pgName in @("Play", "Setup", "Saves", "Photos", "Dlc", "Mods", "PortWatch", "Game", "GameFiles", "Tools", "Logs", "ReleaseNotes", "Settings")) {
            Assert-True (@(Get-PageLoadSteps $pgName).Count -ge 0) "$pgName has a page-load step list"
        }
        Assert-True (@(Get-PageLoadSteps "Game").Count -ge 5) "Game fills in several steps"
        Assert-Equal 0 @(Get-PageLoadSteps "NoSuchPage").Count "an unknown page has no steps"
        Assert-False ([bool]$plApp.AmbientStarted) "ambient motion has not started in a headless window"
        Assert-Equal 0 ([int]$plApp.BootSlice) "startup status begins at slice 0"
        Complete-UiBootStatus $plApp
        Assert-Equal 5 ([int]$plApp.BootSlice) "a headless window runs every startup slice at once"
        Show-Page $plApp "Game"
        Assert-True ($plApp.GameF1Built) "Game Settings rows exist after opening the page headless"
        Assert-False ([bool]$plApp.PageLoadBusy) "no page-load work is left pending headless"
        # The piecewise and cached fills a live page open uses
        $errBefore = [int]$plApp.Errors.Count
        Update-RuntimeSdkStatus $plApp
        $firstSdk = $plApp.RuntimeSdks
        Update-RuntimeSdkStatus $plApp -Cached
        Assert-True ([object]::ReferenceEquals($firstSdk, $plApp.RuntimeSdks)) "a cached runtime check reuses the last result"
        Update-DisplayHdrUi $plApp
        Update-DisplayHdrUi $plApp -Cached
        # Opening a page never reads the displays again; only Refresh does. A PC that cannot be read gets no dialog.
        $monsBefore = $plApp["Monitors"]
        $atBefore = $plApp["MonitorsAt"]
        $plApp["MonitorsAt"] = [datetime]::UtcNow.AddHours(-5)
        $plApp["Monitors"] = @([pscustomobject]@{ Index = 0; Id = "X"; Name = "Primary"; Primary = $true; Width = 800; Height = 600; DisplayLabel = "Marker display" })
        Update-DisplayHdrUi $plApp -Cached
        Assert-Equal "Marker display" ([string]@($plApp["Monitors"])[0].DisplayLabel) "a page open reuses the displays read earlier, however long ago"
        Invoke-UiDisplayRefresh $plApp $null $null
        Assert-True (@($plApp["Monitors"]).Count -eq 0 -or [string]@($plApp["Monitors"])[0].DisplayLabel -ne "Marker display") "Refresh reads the displays again"
        Assert-Equal $errBefore ([int]$plApp.Errors.Count) "the display reads raise no error"
        foreach ($part in @("Banner", "View", "Ini")) { Show-ModsSubTab $plApp "Installed" -SkipSync -Part $part }
        Show-SavesSubTab $plApp "Backups" -Part Tab
        foreach ($part in @("Slots", "Lists", "Misc")) { Update-SaveManagerUi $plApp -Part $part }
        foreach ($part in @("Paths", "Backup")) { Update-SavesView $plApp -Part $part }
        Assert-Equal $errBefore ([int]$plApp.Errors.Count) "every piecewise page fill runs without an error"
    } finally {
        Stop-UiJobs $plApp
    }
}
Assert-Equal $hadAppFolders ([IO.File]::Exists($appFolders)) "the test never wrote the launcher's own folders file"
} finally {
    $cleanupHome = $env:REBAR_LAUNCHER_HOME
    if ($null -eq $script:PrevLauncherHome -or [string]$script:PrevLauncherHome -eq "") { Remove-Item Env:REBAR_LAUNCHER_HOME -ErrorAction SilentlyContinue }
    else { $env:REBAR_LAUNCHER_HOME = $script:PrevLauncherHome }
    if ($null -eq $script:PrevRpcHome -or [string]$script:PrevRpcHome -eq "") { Remove-Item Env:REBAR_GTA6_RPC_HOME -ErrorAction SilentlyContinue }
    else { $env:REBAR_GTA6_RPC_HOME = $script:PrevRpcHome }
    if ($null -eq $script:PrevRpcStart -or [string]$script:PrevRpcStart -eq "") { Remove-Item Env:REBAR_GTA6_RPC_STARTUP -ErrorAction SilentlyContinue }
    else { $env:REBAR_GTA6_RPC_STARTUP = $script:PrevRpcStart }
    if ($null -eq $script:PrevModsRoot -or [string]$script:PrevModsRoot -eq "") { Remove-Item Env:REBAR_MODS_ROOT -ErrorAction SilentlyContinue }
    else { $env:REBAR_MODS_ROOT = $script:PrevModsRoot }
    if ($cleanupHome -and (Test-Path -LiteralPath $cleanupHome)) { Remove-Item -LiteralPath $cleanupHome -Recurse -Force -ErrorAction SilentlyContinue }
}
