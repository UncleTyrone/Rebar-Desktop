# lib/Ui.ps1: the Rebar window (WPF). Loads ui\*.xaml, binds the view to the settings, wires
# every handler and runs the long work (hashing, the game check, the logs bundle, Use this build)
# in background runspaces that a DispatcherTimer polls, so the window never freezes.
# Functions only; Rebar.ps1 calls Show-RebarWindow. New-RebarWindow builds everything
# without showing it, which is what the tests and the headless renders (-Shots) use.
#
# Loose XAML has no code behind, and WPF runs a handler later, outside the function that wired it,
# so handlers are built from a function name (Add-UiHandler) and reach the launcher's state through
# $script:RebarApp (Get-RebarApp), as the old WinForms launcher reached $script:App.
#
# This file stays ASCII: Windows PowerShell 5.1 reads a .ps1 without a BOM as ANSI.

# ---------------------------------------------------------------- XAML

function Get-RebarApp { $script:RebarApp }

function Test-UiAnimations {
    # Windows "Show animations in Windows" (Settings, Accessibility, Visual effects).
    [bool][System.Windows.SystemParameters]::ClientAreaAnimation
}

function Add-RebarAssemblies {
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.Windows.Forms, System.Data, Microsoft.VisualBasic
}

function ConvertFrom-RebarXaml {
    # Parses a XAML file (or -Text) with ui\Theme.xaml put first into the resources of the element
    # named Root (else the document root), so every StaticResource resolves while parsing and the
    # styles stay with Root when Root is rendered on its own. -Animate:$false sets every Dur*
    # duration in the theme to zero, which skips each transition. Returns Root (the parsed object)
    # and Names (every x:Name element in the file's own namescope).
    param([string]$Path = "", [string]$Text = "", [Parameter(Mandatory = $true)][string]$ThemePath, [bool]$Animate = $true)
    $xns = "http://schemas.microsoft.com/winfx/2006/xaml"
    $doc = New-Object System.Xml.XmlDocument
    $doc.PreserveWhitespace = $true   # the space between two <Run>s is text
    if ($Path -ne "") { $doc.Load($Path) } else { $doc.LoadXml($Text) }
    $names = @($doc.SelectNodes("//*[@*[local-name()='Name' and namespace-uri()='$xns']]") | ForEach-Object { $_.GetAttribute("Name", $xns) })

    $theme = New-Object System.Xml.XmlDocument
    $theme.PreserveWhitespace = $true
    $theme.Load($ThemePath)
    if (-not $Animate) {
        foreach ($node in @($theme.DocumentElement.ChildNodes)) {
            if ($node.LocalName -eq "Duration") { $node.InnerText = "0:0:0" }
        }
    }
    $target = $doc.SelectSingleNode("//*[@*[local-name()='Name' and namespace-uri()='$xns']='Root']")
    if ($null -eq $target) { $target = $doc.DocumentElement }
    $holder = $doc.CreateElement($target.LocalName + ".Resources", $target.NamespaceURI)
    [void]$holder.AppendChild($doc.ImportNode($theme.DocumentElement, $true))
    [void]$target.PrependChild($holder)

    $reader = New-Object System.Xml.XmlNodeReader $doc
    try { $root = [System.Windows.Markup.XamlReader]::Load($reader) } finally { $reader.Dispose() }
    $found = @{}
    foreach ($n in $names) {
        $el = $root.FindName($n)
        if ($null -ne $el) { $found[$n] = $el }
    }
    [pscustomobject]@{ Root = $root; Names = $found }
}

# ---------------------------------------------------------------- handlers and errors

function Add-UiHandler($Element, [string]$EventName, [string]$Handler) {
    # $Handler names a function taking ($App, $Control, $Info). Built from text and cached so that
    # it runs wherever WPF calls it without re-parsing thousands of identical scriptblocks.
    if (-not (Test-Path Variable:script:UiHandlerCache) -or $null -eq $script:UiHandlerCache) { $script:UiHandlerCache = @{} }
    if (-not $script:UiHandlerCache.ContainsKey($Handler)) {
        $script:UiHandlerCache[$Handler] = [scriptblock]::Create("param(`$c, `$i) Invoke-UiAction -Handler '$Handler' -Control `$c -Info `$i")
    }
    $Element."add_$EventName"($script:UiHandlerCache[$Handler])
}

function Add-UiRoutedHandler($Element, $RoutedEvent, [string]$Handler) {
    # As Add-UiHandler, for a routed event that bubbles up from template items (row buttons).
    if (-not (Test-Path Variable:script:UiHandlerCache) -or $null -eq $script:UiHandlerCache) { $script:UiHandlerCache = @{} }
    if (-not $script:UiHandlerCache.ContainsKey($Handler)) {
        $script:UiHandlerCache[$Handler] = [scriptblock]::Create("param(`$c, `$i) Invoke-UiAction -Handler '$Handler' -Control `$c -Info `$i")
    }
    $Element.AddHandler($RoutedEvent, [System.Windows.RoutedEventHandler]$script:UiHandlerCache[$Handler])
}

function Invoke-UiAction([string]$Handler, $Control, $Info) {
    # The window has no console (the shortcut hides it), so a failure is shown, never lost.
    $app = Get-RebarApp
    try { & $Handler $app $Control $Info }
    catch { Show-RebarError $_ }
}

function Show-RebarError($Problem, [string]$Title = "Error") {
    $app = Get-RebarApp
    $message = [string]$Problem
    $details = ""
    if ($Problem -is [System.Management.Automation.ErrorRecord]) {
        $message = $Problem.Exception.Message
        if ($null -ne $Problem.InvocationInfo) { $details = "line $($Problem.InvocationInfo.ScriptLineNumber): $($Problem.InvocationInfo.Line.Trim())`r`n" }
        $details += [string]$Problem.ScriptStackTrace
    } elseif ($Problem -is [Exception]) {
        $inner = $Problem
        while ($inner -is [System.Management.Automation.MethodInvocationException] -and $null -ne $inner.InnerException) { $inner = $inner.InnerException }
        $message = $inner.Message
        $details = $Problem.ToString()
    }
    if ($details.Length -gt 4000) { $details = $details.Substring(0, 4000) + " ..." }
    if ($null -ne $app) {
        $app.Errors.Add("$Title`: $message")
        if ($app.ShowingError) { return }
        $app.ShowingError = $true
    }
    try { [void](Show-RebarDialog -Title $Title -Message $message -Details $details -Kind "error" -Buttons @("Close")) }
    catch { [void][System.Windows.MessageBox]::Show("$message`r`n`r`n$details", "Rebar") }
    finally { if ($null -ne $app) { $app.ShowingError = $false } }
}

function Invoke-UiDispatcherError($App, $Control, $Info) {
    # Anything a handler did not catch: show it and keep the window alive.
    $Info.Handled = $true
    $ex = $Info.Exception
    $msg = ""
    try { $msg = [string]$ex.Message } catch { $msg = [string]$ex }
    # HwndTarget.UpdateWindowSettings "Not enough quota" = dispatcher/message queue exhausted
    # (often the intro tick). Opening another dialog needs more HWND quota and cascades.
    if ($msg -match "Not enough quota" -or $msg -match "not enough quota") {
        try { if ($null -ne $App -and $null -ne $App.IntroTimer) { $App.IntroTimer.Stop() } } catch { }
        try { if ($null -ne $App -and $null -ne $App.Intro -and $App.Intro.Running) { Stop-Intro $App -Immediate } } catch { }
        try { Set-Status $App "UI busy (quota); intro stopped. Relaunch if the window looks stuck." "warn" } catch { }
        try { if ($null -ne $App) { $App.Errors.Add("Dispatcher: $msg") } } catch { }
        return
    }
    Show-RebarError $ex
}

# ---------------------------------------------------------------- dialogs

function Get-DialogXaml {
    @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent" ShowInTaskbar="False" ResizeMode="NoResize"
        SizeToContent="Height" Width="632" WindowStartupLocation="CenterOwner" UseLayoutRounding="True">
  <Grid x:Name="Root" Margin="44">
    <Grid.RenderTransform>
      <TransformGroup>
        <ScaleTransform x:Name="DlgScale" ScaleX="1" ScaleY="1" CenterX="272" CenterY="80"/>
        <TranslateTransform x:Name="DlgSlide"/>
      </TransformGroup>
    </Grid.RenderTransform>
    <Border x:Name="DlgCard" CornerRadius="0" Background="{DynamicResource CardFill}" BorderBrush="{StaticResource LineHot}" BorderThickness="1" TextElement.Foreground="{StaticResource Text}" TextElement.FontFamily="{StaticResource UiFont}" TextElement.FontSize="13" ClipToBounds="True">
      <Border.Effect>
        <DropShadowEffect BlurRadius="24" ShadowDepth="6" Direction="270" Opacity="0.45" Color="#FF4FA3"/>
      </Border.Effect>
      <StackPanel>
        <Border Height="4" CornerRadius="0" Margin="0">
          <Rectangle Tag="FlowBand" Fill="{DynamicResource SunsetLoop}"/>
        </Border>
        <StackPanel Margin="26,20,26,22">
          <StackPanel Orientation="Horizontal">
            <Border x:Name="GlyphBack" Width="36" Height="36" CornerRadius="0" Background="{StaticResource Surface3}">
              <TextBlock x:Name="Glyph" Style="{StaticResource Icon}" FontSize="16" HorizontalAlignment="Center" Text="&#xE946;" Foreground="{StaticResource Sky}"/>
            </Border>
            <TextBlock x:Name="TitleText" FontFamily="{StaticResource DisplayFont}" FontSize="18" FontWeight="SemiBold" Margin="14,0,0,0" TextWrapping="Wrap" MaxWidth="460" VerticalAlignment="Center"/>
          </StackPanel>
          <TextBlock x:Name="MessageText" Style="{StaticResource Body}" Margin="0,14,0,0" LineHeight="20"/>
          <Border x:Name="DetailsBox" Style="{StaticResource Well}" Margin="0,14,0,0" Visibility="Collapsed">
            <ScrollViewer MaxHeight="260" VerticalScrollBarVisibility="Auto">
              <TextBlock x:Name="DetailsText" Style="{StaticResource Mono}" TextWrapping="Wrap" LineHeight="18"/>
            </ScrollViewer>
          </Border>
          <StackPanel x:Name="ButtonRow" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,20,0,0"/>
        </StackPanel>
      </StackPanel>
    </Border>
  </Grid>
</Window>
'@
}

function New-RebarDialogWindow {
    # The dialog window, not shown. The first button is the primary one; the last is the answer
    # when the dialog is closed with Esc. Returns Window, Root and Names.
    param([string]$Title, [string]$Message, [string]$Details = "", [string]$Kind = "info", [string[]]$Buttons = @("OK"), [switch]$DeferFlows)
    $app = Get-RebarApp
    $animate = $true
    $theme = ""
    if ($null -ne $app) { $animate = $app.Animate; $theme = $app.ThemePath }
    $dlg = ConvertFrom-RebarXaml -Text (Get-DialogXaml) -ThemePath $theme -Animate $animate
    if ($null -ne $app -and [string]$app.AppRoot -ne "") {
        # The Rebar logo (ui\Rebar.ico) on the dialog too, as on the main window.
        try { [void](Set-RebarWindowBranding $dlg.Root ([string]$app.AppRoot)) } catch { }
    }
    $n = $dlg.Names
    $n.TitleText.Text = $Title
    $n.MessageText.Text = $Message
    if ($Details -ne "") { $n.DetailsText.Text = $Details; $n.DetailsBox.Visibility = "Visible" }
    $looks = @{
        info     = @([char]0xE946, "Sky")
        warn     = @([char]0xE7BA, "Gold")
        error    = @([char]0xEA39, "Bad")
        question = @([char]0xE9CE, "Teal")
    }
    $look = $looks[$Kind]
    if ($null -eq $look) { $look = $looks.info }
    $n.Glyph.Text = [string]$look[0]
    $n.Glyph.Foreground = $n.Root.FindResource($look[1])
    if ($Kind -eq "error" -and $n.ContainsKey("Accent") -and $null -ne $n.Accent) {
        $n.Accent.Background = $n.Root.FindResource("Bad")
    }
    $first = $true
    foreach ($label in $Buttons) {
        $b = New-Object System.Windows.Controls.Button
        $b.Content = $label
        $b.Tag = $label
        $b.Margin = New-Object System.Windows.Thickness 10, 0, 0, 0
        $b.Padding = New-Object System.Windows.Thickness 18, 8, 18, 8
        $b.MinWidth = 96
        if ($first) { $b.Style = $n.Root.FindResource("Primary"); $b.IsDefault = $true; $first = $false }
        $b.add_Click({ $w = [System.Windows.Window]::GetWindow($this); $w.Tag = [string]$this.Tag; $w.Close() })
        [void]$n.ButtonRow.Children.Add($b)
    }
    # Primary Background={DynamicResource Sunset} - dialog Theme copy is static until flows start.
    # -DeferFlows: the flowing accent is made ready now (before the dialog is shown, so it never appears
    # static) but only starts moving once the dialog has settled (Show-RebarDialogWindow releases
    # Held), so the appear animation is the only thing moving until then.
    $held = $null
    if ($DeferFlows -and $null -ne $app) { $held = Invoke-UiWithHeldAnimations $app { Start-UiDialogAccentFlows $app $n.Root } }
    else { Start-UiDialogAccentFlows $app $n.Root }
    $dlg.Root.Tag = $Buttons[$Buttons.Count - 1]
    $dlg.Root.add_KeyDown({ param($s, $e) if ($e.Key -eq [System.Windows.Input.Key]::Escape) { $s.Close() } })
    $n.Root.add_MouseLeftButtonDown({
            try { [System.Windows.Window]::GetWindow($this).DragMove() } catch [System.InvalidOperationException] { }   # the button was already up
        })
    [pscustomobject]@{ Window = $dlg.Root; Root = $dlg.Names.Root; Names = $n; Held = $held }
}

function Get-DialogQueueState($App) {
    # The dialog queue lives on the app: Queue (waiting entries, first in first out) and Busy (one
    # dialog is on screen, or its turn is reserved for one that is about to be).
    if ($null -eq $App) { return $null }
    if (-not $App.ContainsKey("DialogQueue") -or $null -eq $App.DialogQueue) { $App.DialogQueue = (New-Object System.Collections.Generic.List[object]) }
    if (-not $App.ContainsKey("DialogBusy")) { $App.DialogBusy = $false }
    $App
}

function Enter-RebarDialogTurn {
    # Asks for the dialog slot. Only one dialog is ever on screen; the rest wait in order:
    #   "now"    the slot is the caller's (nothing was open or waiting, or its turn came while it waited);
    #   "queued" a notice (one button, nothing to answer) that will be shown, in order, once the ones
    #            before it are closed. The caller carries on at once.
    # A question (two or more buttons) holds the caller until its turn comes - the window keeps
    # running meanwhile - because the caller needs the answer.
    param($App, [bool]$Notice, $Request)
    [void](Get-DialogQueueState $App)
    $queue = $App.DialogQueue
    if (-not $App.DialogBusy -and $queue.Count -eq 0) { $App.DialogBusy = $true; return "now" }
    if ($Notice) {
        [void]$queue.Add([pscustomobject]@{ Kind = "notice"; Request = $Request; Frame = $null })
        Step-RebarDialogQueue $App
        return "queued"
    }
    $entry = [pscustomobject]@{ Kind = "wait"; Request = $null; Frame = (New-Object System.Windows.Threading.DispatcherFrame) }
    [void]$queue.Add($entry)
    Step-RebarDialogQueue $App
    # Already released by the step above (its turn was now): Continue is false and this returns at once.
    [System.Windows.Threading.Dispatcher]::PushFrame($entry.Frame)
    "now"
}

function Exit-RebarDialogTurn($App) {
    # The dialog on screen is closed: the slot goes to the next in line.
    if ($null -eq $App) { return }
    [void](Get-DialogQueueState $App)
    $App.DialogBusy = $false
    Step-RebarDialogQueue $App
}

function Step-RebarDialogQueue($App) {
    # Gives the free slot to the first in line: a waiting question is let go to show itself; a queued
    # notice is shown from the dispatcher (never from inside the close of the dialog before it).
    if ($null -eq $App) { return }
    [void](Get-DialogQueueState $App)
    if ($App.DialogBusy -or $App.DialogQueue.Count -eq 0) { return }
    $next = $App.DialogQueue[0]
    $App.DialogQueue.RemoveAt(0)
    $App.DialogBusy = $true
    if ($next.Kind -eq "wait") { $next.Frame.Continue = $false; return }
    $request = $next.Request
    $show = {
        try { [void](Show-RebarDialogWindow -Request $request) }
        catch { Exit-RebarDialogTurn (Get-RebarApp) }
    }.GetNewClosure()
    [void][System.Windows.Threading.Dispatcher]::CurrentDispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::Background, [System.Action]$show)
}

function Show-RebarDialog {
    # A styled modal dialog. Returns the label of the button pressed (the last one on Esc). When the
    # launcher runs headless (tests, -Shots) nothing is shown: the answer is the next one queued in
    # App.DialogAnswers, else the last button, and the dialog is recorded in App.DialogLog.
    # Dialogs never overlap: one is on screen at a time, the others come after it in the order they
    # were asked (Enter-RebarDialogTurn). A notice (one button) asked while another dialog is open
    # returns at once and appears in its turn; a question waits for its turn, then returns its answer.
    param([string]$Title, [string]$Message, [string]$Details = "", [string]$Kind = "info", [string[]]$Buttons = @("OK"))
    $app = Get-RebarApp
    if ($null -ne $app -and $app.Headless) {
        $answer = $Buttons[$Buttons.Count - 1]
        if ($app.DialogAnswers.Count -gt 0) { $answer = $app.DialogAnswers.Dequeue() }
        $app.DialogLog.Add([pscustomobject]@{ Title = $Title; Message = $Message; Details = $Details; Kind = $Kind; Answer = $answer; Buttons = @($Buttons) })
        return $answer
    }
    $request = @{ Title = $Title; Message = $Message; Details = $Details; Kind = $Kind; Buttons = @($Buttons) }
    if ($null -eq $app) { return (Show-RebarDialogWindow -Request $request -NoQueue) }
    $turn = Enter-RebarDialogTurn $app ($Buttons.Count -le 1) $request
    if ($turn -eq "queued") { return [string]$Buttons[$Buttons.Count - 1] }
    Show-RebarDialogWindow -Request $request
}

function Show-RebarDialogWindow {
    # Shows one dialog now, modal, and returns the button pressed. The caller owns the slot
    # (Enter-RebarDialogTurn); it is given back when the window closes, not when ShowDialog returns,
    # so the next dialog does not wait on message loops that unwind later. -NoQueue: no slot (no app).
    param($Request, [switch]$NoQueue)
    $app = Get-RebarApp
    $slot = @{ Held = (-not $NoQueue); App = $app }
    try {
    $Title = [string]$Request.Title; $Message = [string]$Request.Message; $Details = [string]$Request.Details
    $Kind = [string]$Request.Kind; $Buttons = [string[]]@($Request.Buttons)
    $deferFlows = ($null -ne $app -and [bool]$app.Animate)
    $dlg = New-RebarDialogWindow -Title $Title -Message $Message -Details $Details -Kind $Kind -Buttons $Buttons -DeferFlows:$deferFlows
    if ($null -ne $app -and $null -ne $app.Window -and $app.Window.IsVisible) { $dlg.Window.Owner = $app.Window }
    else { $dlg.Window.WindowStartupLocation = "CenterScreen" }
    $dlg.Window.add_Closed({
            if ($slot.Held) { $slot.Held = $false; Exit-RebarDialogTurn $slot.App }
        }.GetNewClosure())
    if ($null -ne $app -and $app.Animate) {
        # Hidden from the first frame (no flash of the full dialog before the fade), and rendered once into a
        # bitmap while it moves: the shadow and the flowing accent are not redrawn every animation frame.
        $dlg.Window.Content.Opacity = 0
        $cache = New-Object System.Windows.Media.BitmapCache
        $cache.EnableClearType = $false
        $cache.SnapsToDevicePixels = $true
        $dlg.Window.Content.CacheMode = $cache
        $heldFlows = $dlg.Held
        $dlg.Window.add_ContentRendered({
                param($s, $e)
                $root = $s.Content
                if ($null -eq $root) { return }
                $op = [System.Windows.UIElement]::OpacityProperty
                Set-UiAnimation -Target $root -Property $op -From 0 -To 1 -Ms 200 -Ease
                $tg = $root.RenderTransform
                if ($tg -is [System.Windows.Media.TransformGroup] -and $tg.Children.Count -ge 2) {
                    $scale = $tg.Children[0]
                    $slide = $tg.Children[1]
                    Set-UiAnimation -Target $scale -Property ([System.Windows.Media.ScaleTransform]::ScaleXProperty) -From 0.96 -To 1 -Ms 240 -Ease
                    Set-UiAnimation -Target $scale -Property ([System.Windows.Media.ScaleTransform]::ScaleYProperty) -From 0.96 -To 1 -Ms 240 -Ease
                    Set-UiAnimation -Target $slide -Property ([System.Windows.Media.TranslateTransform]::YProperty) -From 10 -To 0 -Ms 240 -Ease
                }
                # Back to live drawing once it has settled, so the text is sharp (ClearType) at rest.
                $t = New-Object System.Windows.Threading.DispatcherTimer
                $t.Interval = [TimeSpan]::FromMilliseconds(300)
                $t.Tag = @{ Root = $root; Held = $heldFlows }
                $t.add_Tick({
                        param($tt, $ee)
                        try {
                            $tt.Stop()
                            $tt.Tag.Root.CacheMode = $null
                            Release-UiHeldAnimations $tt.Tag.Held
                        } catch { }
                    })
                $t.Start()
            }.GetNewClosure())
    }
    [void]$dlg.Window.ShowDialog()
    [string]$dlg.Window.Tag
    } catch {
        # Never shown (or never closed properly): the slot must not stay taken, or no dialog would show again.
        if ($slot.Held) { $slot.Held = $false; Exit-RebarDialogTurn $slot.App }
        throw
    }
}

# ---------------------------------------------------------------- motion

# Looping motion (the ambient glows, the flowing gradients) is set up in two steps so nothing is seen
# before it moves: Invoke-UiWithHeldAnimations does the heavy work while the window or dialog is still
# hidden or covered, collecting the animations it would start (and leaving each target at its starting
# value), and Release-UiHeldAnimations starts them all at once, a moment before the UI is revealed.
function Invoke-UiWithHeldAnimations($App, [scriptblock]$Work) {
    $held = New-Object System.Collections.Generic.List[object]
    $previous = $App.HeldAnimations
    $App.HeldAnimations = $held
    try { $null = & $Work } finally { $App.HeldAnimations = $previous }
    , $held
}

function Add-UiAnimationOrHold($Target, $Property, $Anim) {
    # Starts a looping animation, or holds it while Invoke-UiWithHeldAnimations is collecting. A held
    # animation is a paused clock already applied: the target shows the animation's first frame, and
    # (being animated) a brush put into a resource dictionary is not frozen, which would stop it moving.
    $app = Get-RebarApp
    if ($null -ne $app -and $null -ne $app.HeldAnimations) {
        $clock = $Anim.CreateClock()
        $clock.Controller.Pause()
        $Target.ApplyAnimationClock($Property, $clock)
        [void]$app.HeldAnimations.Add($clock)
        return
    }
    $Target.BeginAnimation($Property, $Anim)
}

function Release-UiHeldAnimations($Held) {
    if ($null -eq $Held) { return }
    foreach ($clock in $Held) {
        try { $clock.Controller.Resume() } catch { }
    }
}

function Set-UiAnimation {
    # Animates one property, or sets it at once when animations are off. -Forever repeats it.
    param($Target, $Property, [double]$From = [double]::NaN, [double]$To, [int]$Ms = 220, [switch]$Forever, [switch]$AutoReverse, [switch]$Ease)
    $app = Get-RebarApp
    if ($null -eq $app -or -not $app.Animate) {
        $Target.BeginAnimation($Property, $null)
        $Target.SetValue($Property, $To)
        return
    }
    $anim = New-Object System.Windows.Media.Animation.DoubleAnimation
    if (-not [double]::IsNaN($From)) { $anim.From = $From }
    $anim.To = $To
    $anim.Duration = New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds($Ms))
    if ($Ease) { $e = New-Object System.Windows.Media.Animation.CubicEase; $e.EasingMode = "EaseOut"; $anim.EasingFunction = $e }
    if ($Forever) { $anim.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever }
    $anim.AutoReverse = [bool]$AutoReverse
    if ($Forever) { Add-UiAnimationOrHold $Target $Property $anim; return }
    $Target.BeginAnimation($Property, $anim)
}

function Stop-UiAnimation($Target, $Property, [double]$Value) {
    $Target.BeginAnimation($Property, $null)
    $Target.SetValue($Property, $Value)
}

function Get-TemplatePart($Control, [string]$Name) {
    [void]$Control.ApplyTemplate()
    if ($null -eq $Control.Template) { return $null }
    $Control.Template.FindName($Name, $Control)
}

function Set-Shimmer($Control, [bool]$On, [double]$Travel = 420) {
    # The sweep of light across the Launch button (while ready) or a progress bar (while busy):
    # a repeating animation, so it only runs when animations are on.
    $app = Get-RebarApp
    $shine = Get-TemplatePart $Control "Shine"
    if ($null -eq $shine) { return }
    $x = [System.Windows.Media.TranslateTransform]::XProperty
    # A template's transform is shared and frozen; the shine gets its own before it moves.
    if ($shine.RenderTransform.IsFrozen) { $shine.RenderTransform = New-Object System.Windows.Media.TranslateTransform (-$shine.Width - 20), 0 }
    if (-not $On -or -not $app.Animate) {
        $shine.Opacity = 0
        $shine.RenderTransform.BeginAnimation($x, $null)
        return
    }
    $shine.Opacity = 1
    $frames = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
    [void]$frames.KeyFrames.Add((New-Object System.Windows.Media.Animation.LinearDoubleKeyFrame (-$shine.Width - 20), ([System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::Zero))))
    [void]$frames.KeyFrames.Add((New-Object System.Windows.Media.Animation.EasingDoubleKeyFrame $Travel, ([System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds(1300)))))
    [void]$frames.KeyFrames.Add((New-Object System.Windows.Media.Animation.DiscreteDoubleKeyFrame $Travel, ([System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds(3600)))))
    $frames.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
    $shine.RenderTransform.BeginAnimation($x, $frames)
}

function Set-Pulse($Element, [bool]$On) {
    # The slow breathing of a status dot while the game runs (a steady dot without animations).
    $op = [System.Windows.UIElement]::OpacityProperty
    $app = Get-RebarApp
    if ($On -and $app.Animate) { Set-UiAnimation -Target $Element -Property $op -From 1 -To 0.3 -Ms 900 -Forever -AutoReverse }
    else { Stop-UiAnimation $Element $op 1 }
}

# ---------------------------------------------------------------- small helpers

function Get-UiBrush($App, [string]$Key) { $App.Root.FindResource($Key) }

function Format-Bytes([double]$Bytes) {
    if ($Bytes -ge 1GB) { return "{0:N2} GB" -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return "{0:N1} MB" -f ($Bytes / 1MB) }
    if ($Bytes -ge 1KB) { return "{0:N0} KB" -f ($Bytes / 1KB) }
    "{0:N0} B" -f $Bytes
}

function Get-Dot { [string][char]0x00B7 }

function Get-RebarPathLabel([string]$Path) {
    # The folder or file name people recognize. The full path stays on the tooltip.
    $raw = ([string]$Path).Trim().Trim('"').TrimEnd('\')
    if ($raw -eq "") { return "" }
    $leaf = ""
    try { $leaf = [IO.Path]::GetFileName($raw) } catch { $leaf = "" }
    if ($leaf -eq "") { return $raw }
    $leaf
}

function Get-UiFolderBoxStore($App) {
    if ($null -eq $App.FolderBoxPaths) { $App.FolderBoxPaths = @{} }
    $App.FolderBoxPaths
}

function Set-UiFolderBox($App, $Box, [string]$Path) {
    if ($null -eq $Box) { return }
    $full = [string]$Path
    $store = Get-UiFolderBoxStore $App
    $store[[string]$Box.Name] = $full
    $Box.ToolTip = if ($full -eq "") { $null } else { $full }
    $exists = $false
    if ($full -ne "") { try { $exists = [IO.Directory]::Exists($full) } catch { $exists = $false } }
    try { $Box.BorderBrush = Get-UiBrush $App $(if ($full -eq "") { "Line" } elseif ($exists) { "Ok" } else { "Bad" }) } catch { }
    $shown = if ($Box.IsKeyboardFocusWithin -or $full -eq "") { $full } else { Get-RebarPathLabel $full }
    if ([string]$Box.Text -eq $shown) { return }
    $was = [bool]$App.Loading
    $App.Loading = $true
    try { $Box.Text = $shown } finally { $App.Loading = $was }
}

function Get-UiFolderBoxPath($App, $Box) {
    if ($null -eq $Box) { return "" }
    $typed = ([string]$Box.Text).Trim()
    $stored = ""
    $store = Get-UiFolderBoxStore $App
    if ($store.ContainsKey([string]$Box.Name)) { $stored = [string]$store[[string]$Box.Name] }
    if ($Box.IsKeyboardFocusWithin) { return (Format-FolderPath $typed) }
    if ($stored -ne "" -and [string]::Equals($typed, (Get-RebarPathLabel $stored), [StringComparison]::OrdinalIgnoreCase)) {
        return (Format-FolderPath $stored)
    }
    Format-FolderPath $typed
}

function Invoke-UiFolderBoxFocus($App, $Control, $Info) {
    if ($null -eq $Control) { return }
    $store = Get-UiFolderBoxStore $App
    if (-not $store.ContainsKey([string]$Control.Name)) { return }
    $full = [string]$store[[string]$Control.Name]
    if ($full -eq "") { return }
    $was = [bool]$App.Loading
    $App.Loading = $true
    try {
        $Control.Text = $full
        try { $Control.SelectAll() } catch { }
    } finally { $App.Loading = $was }
}

function Invoke-UiFolderBoxBlur($App, $Control, $Info) {
    if ($null -eq $Control -or [bool]$App.Loading) { return }
    $typed = ([string]$Control.Text).Trim()
    $store = Get-UiFolderBoxStore $App
    $stored = if ($store.ContainsKey([string]$Control.Name)) { [string]$store[[string]$Control.Name] } else { "" }
    $label = if ($stored -eq "") { "" } else { Get-RebarPathLabel $stored }
    if (-not [string]::Equals($typed, $label, [StringComparison]::OrdinalIgnoreCase) -and -not [string]::Equals($typed, $stored, [StringComparison]::OrdinalIgnoreCase)) {
        $store[[string]$Control.Name] = $typed
        $stored = $typed
    } elseif ([string]::Equals($typed, $stored, [StringComparison]::OrdinalIgnoreCase)) {
        $stored = $typed
    }
    Set-UiFolderBox $App $Control $stored
}

function Set-UiPathCaption($App, $Block, [string]$Path, [string]$Ready, [string]$Missing) {
    if ($null -eq $Block) { return }
    $full = [string]$Path
    if ($full -eq "") {
        $Block.Text = $Missing
        $Block.ToolTip = $Missing
        try { $Block.Foreground = Get-UiBrush $App "Muted" } catch { }
        return
    }
    $Block.Text = $Ready
    $Block.ToolTip = $full
    try { $Block.Foreground = Get-UiBrush $App "Text" } catch { }
}

function Get-UiRuntimeNote([string]$Note, [bool]$Present) {
    $n = ([string]$Note).Trim()
    if ($n -match '^(?i)found:') { return "Ready" }
    if ($n -match '^(?i)(not found|not installed|missing:)') { return "Not found" }
    if ($n.Length -gt 72) { return $(if ($Present) { "Ready" } else { "Not installed" }) }
    if ($n -eq "") { return $(if ($Present) { "Ready" } else { "Not found" }) }
    $n
}

function Get-CachedSha256([string]$Path, $Cache) {
    # The SHA-256 Get-FileSha256 has cached for this file as it is now (its key: full path, size,
    # last write time), or "" when it is not hashed yet. Never hashes, so it is safe on the UI thread.
    if ($Path -eq "" -or $null -eq $Cache) { return "" }
    $info = New-Object System.IO.FileInfo $Path
    if (-not $info.Exists) { return "" }
    $key = "{0}|{1}|{2}" -f $info.FullName.ToLowerInvariant(), $info.Length, $info.LastWriteTimeUtc.Ticks
    if ($Cache.ContainsKey($key)) { return [string]$Cache[$key] }
    ""
}

function Copy-RebarSettings($Settings) {
    # A run gets its own copy, so changing the form while the game runs does not change its guard.
    $copy = [ordered]@{}
    foreach ($k in $Settings.Keys) { $copy[$k] = $Settings[$k] }
    $copy.Switches = @(@($Settings.Switches) | ForEach-Object { New-SwitchRow ([string]$_.Name) ([string]$_.Value) })
    $copy
}

function ConvertTo-UiNumber([string]$Text) {
    # A number typed with a dot or this PC's decimal mark, or $null.
    $value = 0.0
    $styles = [Globalization.NumberStyles]::Float
    if ([double]::TryParse($Text.Trim(), $styles, [Globalization.CultureInfo]::InvariantCulture, [ref]$value)) { return $value }
    if ([double]::TryParse($Text.Trim(), $styles, [Globalization.CultureInfo]::CurrentCulture, [ref]$value)) { return $value }
    $null
}

function Set-Status($App, [string]$Text, [string]$Kind = "info") {
    # Records status events for logs and tests. Bottom-left StatusDot/StatusText belong
    # exclusively to Game files status (Update-GameFilesStatus).
    $App.StatusLog.Add("[$Kind] $Text")
}

function Update-GameFilesStatus($App) {
    # Drives the bottom-left status indicator from the Game files check state.
    # Red (Bad): reference missing, game folder/exe missing, check running, check failed,
    #            unchecked/stale, or any MISSING files.
    # Orange (Orange): checked, no missing files, 1+ hash/size mismatches (DIFFERENT).
    # Green (Ok): in-session check passed (0 missing, 0 different) or valid cached pass.
    $e = $App.El
    $ref = $App.Reference
    $gameDir = [string]$App.Folders.GameDir
    $gameExe = (Get-RebarPaths $App.Folders).GameExe
    $hasGame = ($gameDir -ne "" -and [IO.File]::Exists($gameExe))
    $r = $App.CheckResult
    $brush = "Bad"
    $text = "Game files: not checked"

    if ($null -eq $ref) {
        $brush = "Bad"
        $text = "Game files: reference list missing"
    } elseif (-not $hasGame) {
        $brush = "Bad"
        $text = "Game files: not found"
    } elseif ($null -ne $App.CheckJob) {
        $brush = "Bad"
        $text = "Game files: checking..."
    } elseif ([string]$App.CheckError -ne "") {
        $brush = "Bad"
        $text = "Game files: check failed"
    } elseif ($null -ne $r) {
        if ($r.Counts.MISSING -gt 0) {
            $brush = "Bad"
            $text = "Game files: $($r.Counts.MISSING) missing"
            if ($r.Counts.DIFFERENT -gt 0) { $text += ", $($r.Counts.DIFFERENT) different" }
        } elseif ($r.Counts.DIFFERENT -gt 0) {
            $brush = "Orange"
            $n = $r.Counts.DIFFERENT
            if ($n -eq 1) { $text = "Game files: 1 hash mismatch" }
            else { $text = "Game files: $n hash mismatches" }
        } else {
            $brush = "Ok"
            $n = $r.Counts.OK
            $text = "Game files: verified ($n files)"
            if ($r.Counts.EXTRA -gt 0) { $text = "Game files: verified ($n files, $($r.Counts.EXTRA) extra)" }
        }
    } elseif (-not (Test-GameCheckNeeded $App.CheckCache $ref $gameDir)) {
        $brush = "Ok"
        $text = "Game files: verified"
    } else {
        $brush = "Bad"
        $text = "Game files: not checked"
    }

    $e.StatusDot.Fill = Get-UiBrush $App $brush
    $e.StatusText.Text = $text
}

function Update-D3d12Status($App, [switch]$Force) {
    # Probes local Direct3D 12 availability and updates the bottom-bar D3D12 indicator.
    $res = $null
    try {
        if ($null -ne $App.D3d12Probe) { $res = & $App.D3d12Probe }
        else { $res = Test-Direct3D12 -Force:$Force }
    } catch {
        $res = [pscustomobject]@{ IsWindows = $true; HasDll = $false; Enabled = $false; HResult = -1; Detail = "Direct3D 12 check failed: $($_.Exception.Message)" }
    }
    $App.D3d12 = $res
    $e = $App.El
    if (-not $e.ContainsKey("D3d12Dot") -or -not $e.ContainsKey("D3d12Text")) { return }
    if ($null -ne $res -and $res.Enabled) {
        $e.D3d12Dot.Fill = Get-UiBrush $App "Ok"
        $e.D3d12Text.Text = "Direct3D 12: enabled"
        if ($e.ContainsKey("D3d12Status")) { $e.D3d12Status.ToolTip = "$($res.Detail). Click to re-check." }
    } else {
        $e.D3d12Dot.Fill = Get-UiBrush $App "Orange"
        $e.D3d12Text.Text = "Direct3D 12: not enabled"
        $detail = if ($null -ne $res -and [string]$res.Detail -ne "") { "$($res.Detail) " } else { "" }
        if ($e.ContainsKey("D3d12Status")) { $e.D3d12Status.ToolTip = "${detail}Click for setup instructions and to re-check." }
    }
}

function Get-D3d12NoticeText($D3d12Result) {
    $detail = ""
    if ($null -ne $D3d12Result -and $null -ne $D3d12Result.PSObject.Properties["Detail"]) {
        $detail = [string]$D3d12Result.Detail
    }
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("Direct3D 12 is not currently enabled on this PC. Rebar requires Direct3D 12 (feature level 12_0) to run the game.")
    if ($detail -ne "") { $lines.Add("Detected: $detail") }
    $lines.Add("")
    $lines.Add("To enable Direct3D 12:")
    $lines.Add("1. Update Windows 10 or Windows 11 via Windows Update (Direct3D 12 is built into Windows).")
    $lines.Add("2. Install the latest GPU driver from amd.com/en/support, nvidia.com/drivers, or intel.com/download.")
    $lines.Add("3. Run dxdiag (Display tab) to verify Feature Levels include 12_0 or higher.")
    $lines.Add("On Windows 10, Play can fetch Microsoft's newer Direct3D 12 runtime and keep it only when Microsoft signed it. The question is skipped under Wine.")
    $lines -join "`r`n"
}

function Test-ShouldShowD3d12Notice($App) {
    # True on first launch only when Direct3D 12 is not enabled and not already shown.
    if ($null -eq $App -or $null -eq $App.D3d12) { return $false }
    if ($App.D3d12.Enabled -or $App.D3d12Notified) { return $false }
    $true
}

function Show-D3d12InstallNotice($App) {
    $App.D3d12Notified = $true
    $answer = Show-RebarDialog -Title "Direct3D 12 not enabled" -Kind "warn" -Buttons @("Check again", "Dismiss") `
        -Message (Get-D3d12NoticeText $App.D3d12)
    if ($answer -eq "Check again") {
        Update-D3d12Status $App -Force
        if ($null -ne $App.D3d12 -and $App.D3d12.Enabled) {
            Set-Status $App "Direct3D 12 is now enabled." "ok"
        } else {
            Set-Status $App "Direct3D 12 is still not enabled." "warn"
        }
    }
}

function Update-RuntimeSdkStatus($App, [switch]$WithScript, [switch]$Cached) {
    # The Runtimes panel on the Tools page: for the selected rebar.exe, which vendor runtimes are
    # present or missing, what a missing one costs (the document's wording), and which switch the
    # launch will set for a folder found outside rebar.exe's own search. The check itself reads only;
    # the panel's Fetch buttons download through get-runtimes.ps1 -Fetch (Start-RuntimeFetch).
    # -WithScript also runs get-runtimes.ps1 -Status in a child PowerShell (~1s): only for Re-check,
    # never on every boot (that delayed the window).
    if ($null -eq $App -or $null -eq $App.El) { return }
    # -Cached (a page open) reuses the result from the last 30 s for the same build.
    $status = $null
    if ($Cached -and -not $WithScript -and $App.ContainsKey("RuntimeSdksAt") -and $App.ContainsKey("RuntimeSdksExe") -and $null -ne $App.RuntimeSdks -and
        [string]$App.RuntimeSdksExe -eq [string]$App.Settings.Exe -and ([datetime]::UtcNow - [datetime]$App.RuntimeSdksAt).TotalSeconds -lt 30) {
        $status = $App.RuntimeSdks
    }
    if ($null -eq $status) {
        $status = Get-RuntimeSdkStatus `
            -ExePath ([string]$App.Settings.Exe) `
            -SourceDir ([string]$App.Folders.SourceDir) `
            -AppRoot ([string]$App.AppRoot) `
            -FidelityFxDir ([string]$App.Folders.FidelityFxDir) `
            -LaunchEnv (Get-GameEnvironment $App.Settings $App.Folders -NoRuntimes) `
            -Root ([string]$App.Folders.Root)
        if ($WithScript) { $status = Add-RuntimesScriptInfo $status ([string]$App.AppRoot) }
        $App["RuntimeSdksAt"] = [datetime]::UtcNow
        $App["RuntimeSdksExe"] = [string]$App.Settings.Exe
    }
    $App.RuntimeSdks = $status
    $e = $App.El
    $missing = @($status.Missing)
    $exe = [string]$App.Settings.Exe
    $haveExe = $exe -ne "" -and [IO.File]::Exists($exe)
    $canFetch = $haveExe -and (Find-RuntimesScript ([string]$App.AppRoot)) -ne ""
    $fetchable = @(Get-RuntimeFetchIds $status)
    if ($e.ContainsKey("RuntimeSdkLede")) {
        if (-not $haveExe) {
            $e.RuntimeSdkLede.Text = "Select a build on Play to check and download missing runtimes."
        } elseif ($missing.Count -eq 0) {
            $e.RuntimeSdkLede.Text = "All runtimes are installed and ready for the selected build."
        } elseif ($canFetch -and $fetchable.Count -gt 0) {
            $e.RuntimeSdkLede.Text = "$($missing.Count) runtimes missing. Download Missing installs them."
        } else {
            $e.RuntimeSdkLede.Text = "$($missing.Count) runtimes missing for this build."
        }
    }
    if ($e.ContainsKey("RuntimeSdkFetch")) {
        $busy = $null -ne $App.RuntimeFetch -and -not $App.RuntimeFetch.HasExited
        $e.RuntimeSdkFetch.IsEnabled = $canFetch -and $fetchable.Count -gt 0 -and -not $busy
        $e.RuntimeSdkFetch.Visibility = $(if ($canFetch) { "Visible" } else { "Collapsed" })
    }
    if (-not $e.ContainsKey("RuntimeRows")) { return }
    $panel = $e.RuntimeRows
    $panel.Children.Clear()
    foreach ($item in @($status.Items)) {
        $row = New-Object System.Windows.Controls.Grid
        $row.Margin = New-Object System.Windows.Thickness(0, 0, 0, 8)
        foreach ($w in @("Auto", "*", "Auto")) {
            $col = New-Object System.Windows.Controls.ColumnDefinition
            $col.Width = if ($w -eq "Auto") { [System.Windows.GridLength]::Auto } else { New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star) }
            $row.ColumnDefinitions.Add($col)
        }
        $dot = New-Object System.Windows.Shapes.Rectangle
        $dot.Width = 8; $dot.Height = 8
        $dot.VerticalAlignment = "Top"
        $dot.Margin = New-Object System.Windows.Thickness(0, 5, 10, 0)
        $dot.Fill = Get-UiBrush $App $(if ($item.Present) { "Ok" } elseif ($item.Needed -eq "needed") { "Bad" } else { "Orange" })
        [void]$row.Children.Add($dot)
        $stack = New-Object System.Windows.Controls.StackPanel
        [System.Windows.Controls.Grid]::SetColumn($stack, 1)
        $title = New-Object System.Windows.Controls.TextBlock
        $title.FontSize = 12; $title.FontWeight = "SemiBold"
        $isAddon = $null -ne $item.PSObject.Properties["Addon"]
        $state = if ($item.Present) { "Ready" } elseif ($isAddon) { "Not installed" } else { "Missing" }
        $title.Text = [string]$item.Label
        $title.Foreground = Get-UiBrush $App "Text"
        [void]$stack.Children.Add($title)
        $badge = New-Object System.Windows.Controls.TextBlock
        $badge.Text = $state
        $badge.FontSize = 10.5
        $badge.FontWeight = "SemiBold"
        $badge.Foreground = Get-UiBrush $App $(if ($item.Present) { "Ok" } elseif ($item.Needed -eq "needed") { "Bad" } else { "Orange" })
        [void]$stack.Children.Add($badge)
        $note = Get-UiRuntimeNote ([string]$item.Note) ([bool]$item.Present)
        $tip = [string]$item.Note
        if (-not $item.Present -and [string]$item.Cost -ne "") { $tip = ($tip + "`n" + [string]$item.Cost).Trim() }
        if ($item.PSObject.Properties["Script"] -and [string]$item.Script -ne "") { $tip = ($tip + "`n" + [string]$item.Script).Trim() }
        if ($tip -ne "") { $stack.ToolTip = $tip }
        if ($note -ne "" -and $note -ne $state) {
            $tb = New-Object System.Windows.Controls.TextBlock
            $tb.Style = $App.Root.FindResource("Caption")
            $tb.FontSize = 10.5
            $tb.TextWrapping = "Wrap"
            $tb.Text = $note
            [void]$stack.Children.Add($tb)
        }
        [void]$row.Children.Add($stack)
        if ($canFetch -and $fetchable -contains [string]$item.Id) {
            $btn = New-Object System.Windows.Controls.Button
            $btn.Content = "Fetch"
            $btn.Tag = [string]$item.Id
            $btn.FontSize = 11; $btn.MinHeight = 24; $btn.Height = 24
            $btn.Padding = New-Object System.Windows.Thickness(10, 0, 10, 0)
            $btn.Margin = New-Object System.Windows.Thickness(10, 0, 0, 0)
            $btn.VerticalAlignment = "Top"
            $btn.ToolTip = "Download $($item.Label) from its vendor"
            $btn.IsEnabled = -not ($null -ne $App.RuntimeFetch -and -not $App.RuntimeFetch.HasExited)
            [System.Windows.Controls.Grid]::SetColumn($btn, 2)
            Add-UiHandler $btn "Click" "Invoke-UiRuntimeFetchOne"
            [void]$row.Children.Add($btn)
        }
        if ($isAddon -and $null -ne $item.PSObject.Properties["Action"] -and $haveExe) {
            $abtn = New-Object System.Windows.Controls.Button
            $abtn.Content = [string]$item.ActionLabel
            $abtn.Tag = [string]$item.Action
            $abtn.FontSize = 11; $abtn.MinHeight = 24; $abtn.Height = 24
            $abtn.Padding = New-Object System.Windows.Thickness(10, 0, 10, 0)
            $abtn.Margin = New-Object System.Windows.Thickness(10, 0, 0, 0)
            $abtn.VerticalAlignment = "Top"
            $abtn.ToolTip = switch ([string]$item.Action) {
                "optiscaler-download" { "Download and install OptiScaler for this build, up to 6x" }
                "optiscaler-mfg" { "Download MFG Unlocker so OptiScaler can use 5x and 6x" }
                "optiscaler-nvidia" { "Add the Streamline files OptiScaler needs for DLSS" }
                default { "" }
            }
            [System.Windows.Controls.Grid]::SetColumn($abtn, 2)
            Add-UiHandler $abtn "Click" "Invoke-UiRuntimeAddonAction"
            [void]$row.Children.Add($abtn)
        }
        [void]$panel.Children.Add($row)
    }
}

function Get-FetchableRuntimeIds {
    # All 12 pure-vodka v0.7.7 runtimes get-runtimes.ps1 can fetch ("shader-replace" is built by cargo).
    @("d3d12", "sdl", "dlss", "dlss-rr", "dlss-latewarp", "dlss-nr", "dlss-nr-compat", "dlss-int8", "streamline", "fsr", "xess", "mfg")
}

function Get-ExperimentalRuntimeIds {
    # Opt-in 745 MB DLSS 5 Neural Rendering weights: never pulled by bulk "Fetch missing", only when clicked explicitly.
    @("dlss-nr", "dlss-nr-compat")
}

function Get-RuntimeFetchIds($Status) {
    # The panel's missing non-experimental runtimes that get-runtimes.ps1 -Fetch can download, in the panel's order.
    $ids = New-Object System.Collections.Generic.List[string]
    $exp = Get-ExperimentalRuntimeIds
    foreach ($i in @($Status.Items)) {
        $id = [string]$i.Id
        if (-not $i.Present -and (Get-FetchableRuntimeIds) -contains $id -and $exp -notcontains $id) { $ids.Add($id) }
    }
    $ids.ToArray()
}

function Get-RuntimeFetchPlan([string[]]$Ids, [string]$HomeDir) {
    # One get-runtimes.ps1 -Fetch call per runtime: { Fetch = its id; To = the folder, "" for the default }.
    # d3d12 (<exe>\D3D12\), sdl (beside rebar.exe), and dlss-nr-compat (<exe>\dlss-nr-compat\) MUST live beside
    # rebar.exe so To = "". dlss-rr / dlss-latewarp / dlss-nr share %LOCALAPPDATA%\rebar\dlss with nvngx_dlss.dll.
    # All other runtimes live under %LOCALAPPDATA%\rebar\<id> so builds\ wipes never remove them.
    $plan = New-Object System.Collections.Generic.List[object]
    $want = @($Ids | ForEach-Object { ([string]$_).ToLowerInvariant() } | Where-Object { (Get-FetchableRuntimeIds) -contains $_ })
    foreach ($id in (Get-FetchableRuntimeIds)) {
        if ($want -notcontains $id) { continue }
        if ($id -eq "streamline" -and $want -contains "dlss") { continue }
        $to = switch ($id) {
            "d3d12"          { "" }
            "sdl"            { "" }
            "dlss-nr-compat" { "" }
            "dlss-rr"        { [IO.Path]::Combine($HomeDir, "dlss") }
            "dlss-latewarp"  { [IO.Path]::Combine($HomeDir, "dlss") }
            "dlss-nr"        { [IO.Path]::Combine($HomeDir, "dlss") }
            default          { [IO.Path]::Combine($HomeDir, $id) }
        }
        $plan.Add([pscustomobject]@{ Fetch = $id; To = $to })
    }
    $plan.ToArray()
}

function Get-RuntimeFetchCommand([string]$Script, [string]$Exe, $Plan) {
    # The PowerShell text the fetch runs (hidden, its output in a log): each get-runtimes.ps1 -Fetch
    # call in turn, then what the exit code means (get-runtimes.ps1's codes), and that code as its
    # own exit code. ASCII only; every path single-quoted.
    $q = { param($s) "'" + ([string]$s).Replace("'", "''") + "'" }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("`$host.UI.RawUI.WindowTitle = 'Rebar: fetching runtimes'")
    [void]$sb.AppendLine("`$rc = 0")
    foreach ($p in @($Plan)) {
        $call = "& " + (& $q $Script) + " -Fetch " + $p.Fetch + " -Exe " + (& $q $Exe)
        if ([string]$p.To -ne "") { $call += " -To " + (& $q $p.To) }
        [void]$sb.AppendLine("Write-Host ''; Write-Host '== " + $p.Fetch + "' -ForegroundColor Cyan")
        [void]$sb.AppendLine("`$global:LASTEXITCODE = 0; " + $call)
        [void]$sb.AppendLine("if (`$LASTEXITCODE -ne 0 -and `$rc -eq 0) { `$rc = `$LASTEXITCODE }")
    }
    [void]$sb.AppendLine("Write-Host ''")
    [void]$sb.AppendLine("switch (`$rc) {")
    [void]$sb.AppendLine("  0 { Write-Host 'Done.' -ForegroundColor Green }")
    [void]$sb.AppendLine("  3 { Write-Host 'Could not download (exit 3): offline, blocked, or the vendor did not answer. Check the connection and try again.' -ForegroundColor Yellow }")
    [void]$sb.AppendLine("  4 { Write-Host 'A download failed verification (exit 4): hash, signature or size. Nothing was installed for it.' -ForegroundColor Yellow }")
    [void]$sb.AppendLine("  5 { Write-Host 'A target folder is not writable (exit 5). See the message above.' -ForegroundColor Yellow }")
    [void]$sb.AppendLine("  6 { Write-Host 'Not enough disk space (exit 6).' -ForegroundColor Yellow }")
    [void]$sb.AppendLine("  default { Write-Host ('Ended with exit code ' + `$rc + '.') -ForegroundColor Yellow }")
    [void]$sb.AppendLine("}")
    [void]$sb.AppendLine("exit `$rc")
    $sb.ToString()
}

function Get-RuntimeShortLabel([string]$Id) {
    $map = @{
        d3d12 = "Direct3D 12 Agility SDK"
        sdl = "SDL3 Controller Support"
        dlss = "NVIDIA DLSS & Streamline"
        "dlss-rr" = "NVIDIA DLSS Ray Reconstruction"
        "dlss-latewarp" = "NVIDIA Reflex 2 Frame Warp"
        "dlss-nr" = "DLSS 5 Neural Rendering (RTX 50)"
        "dlss-nr-compat" = "DLSS 5 Neural Rendering (RTX 20/30/40)"
        "dlss-int8" = "DLSS INT8 Accelerator (RTX 20/30)"
        streamline = "NVIDIA Streamline"
        fsr = "AMD FidelityFX (FSR)"
        xess = "Intel XeSS"
        mfg = "Universal MFG-Unlocker"
        "shader-replace" = "Replacement Shaders"
    }
    $k = ([string]$Id).ToLowerInvariant()
    if ($map.ContainsKey($k)) { return [string]$map[$k] }
    [string]$Id
}

function Get-RuntimeShortSummary([string]$Id) {
    $map = @{
        d3d12 = "Updated Direct3D 12 runtime for graphics stability"
        sdl = "DualSense and extended controller support"
        dlss = "NVIDIA DLSS upscaling and frame generation"
        "dlss-rr" = "AI denoiser for ray-traced lighting and reflections"
        "dlss-latewarp" = "Low-latency camera and frame reprojection"
        "dlss-nr" = "Experimental neural rendering weights for RTX 50"
        "dlss-nr-compat" = "Experimental openNR weights for RTX 20/30/40"
        "dlss-int8" = "INT8 tensor acceleration for RTX 20/30 GPUs"
        streamline = "DLSS frame generation pacing and Multi Frame Generation"
        fsr = "AMD FSR upscaling and frame generation"
        xess = "Intel XeSS upscaling and frame generation"
        mfg = "Multi Frame Generation unlocker for RTX 20/30/40"
    }
    $k = ([string]$Id).ToLowerInvariant()
    if ($map.ContainsKey($k)) { return [string]$map[$k] }
    ""
}

function Get-RuntimeFetchText([string[]]$Ids) {
    # Human-readable summary of what a fetch downloads.
    $words = @{
        d3d12 = "the D3D12 Agility SDK"; sdl = "SDL3 3.4.20"; dlss = "DLSS and Streamline"
        "dlss-rr" = "DLSS Ray Reconstruction"; "dlss-latewarp" = "NVIDIA Reflex 2 Frame Warp"
        "dlss-nr" = "DLSS 5 Neural Rendering (RTX 50)"; "dlss-nr-compat" = "DLSS 5 Neural Rendering (RTX 20/30/40 openNR)"
        "dlss-int8" = "DLSS INT8 Accelerator"; streamline = "NVIDIA Streamline"
        fsr = "AMD FSR"; xess = "Intel XeSS 3.0.2"; mfg = "Universal MFG-Unlocker 1.7.3"
    }
    (@($Ids | ForEach-Object { if ($words.ContainsKey([string]$_)) { $words[[string]$_] } else { [string]$_ } }) -join ", ")
}

function Format-RuntimeBulletList([string[]]$Ids) {
    (@($Ids | ForEach-Object { "- $(Get-RuntimeShortLabel ([string]$_))" }) -join "`r`n")
}

function Start-RuntimeFetch($App, [string[]]$Ids) {
    # Downloads the requested runtimes in the background (hidden PowerShell running get-runtimes.ps1),
    # writing detailed output to <home>\logs\runtime-fetch.log. Complete-RuntimeFetch notifies on completion.
    $exe = [string]$App.Settings.Exe
    if ($exe -eq "" -or -not [IO.File]::Exists($exe)) { Set-Status $App "Select a build on Play first before downloading runtimes." "warn"; return }
    $script = Find-RuntimesScript ([string]$App.AppRoot)
    if ($script -eq "") { [void](Show-RebarDialog -Title "Runtime Downloader Unavailable" -Kind "error" -Message "The runtime download helper could not be found in this launcher installation."); return }
    if ($null -ne $App.RuntimeFetch -and -not $App.RuntimeFetch.HasExited) {
        [void](Show-RebarDialog -Title "Download Already Running" -Kind "info" -Buttons @("OK") -Message "A runtime download is already in progress. You will be notified as soon as it finishes.")
        return
    }
    $plan = @(Get-RuntimeFetchPlan $Ids (Get-RebarHomeDir))
    if ($plan.Count -eq 0) { Set-Status $App "All requested runtimes are already installed." "ok"; return }
    $command = Get-RuntimeFetchCommand $script $exe $plan
    $App.RuntimeFetchCommand = $command
    $planIds = @($plan | ForEach-Object { [string]$_.Fetch })
    $names = $planIds -join ", "
    if ($App.Headless) { $App.Opened.Add("fetch: $names"); return }
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    $logDir = [IO.Path]::Combine((Get-RebarHomeDir), "logs")
    [void][IO.Directory]::CreateDirectory($logDir)
    $log = [IO.Path]::Combine($logDir, "runtime-fetch.log")
    $words = Get-RuntimeFetchText $planIds
    try {
        $p = Start-Process -FilePath "powershell.exe" -WindowStyle Hidden -PassThru -WorkingDirectory ([IO.Path]::GetDirectoryName($script)) `
            -RedirectStandardOutput $log -RedirectStandardError ($log + ".err") `
            -ArgumentList ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand " + $encoded)
        [void]$p.Handle                                                         # keeps the exit code readable
    } catch {
        [void](Show-RebarDialog -Title "Download Could Not Start" -Kind "error" -Buttons @("OK") -Message "Could not start the runtime download: $($_.Exception.Message)")
        return
    }
    $App.RuntimeFetch = $p
    $App.RuntimeFetchIds = $planIds
    $App.RuntimeFetchNames = $words
    $App.RuntimeFetchLog = $log
    try { Update-UiFetchButtons $App } catch { }
    if ($planIds.Count -eq 1) {
        $single = Get-RuntimeShortLabel $planIds[0]
        Set-Status $App "Downloading $single..." "info"
        [void](Show-RebarDialog -Title "Downloading $single" -Kind "info" -Buttons @("OK") `
            -Message "Downloading $single in the background.`r`n`r`nYou can keep using Rebar - you will be notified as soon as it finishes.")
    } else {
        $bullets = Format-RuntimeBulletList $planIds
        Set-Status $App "Downloading $($planIds.Count) runtimes..." "info"
        [void](Show-RebarDialog -Title "Downloading Runtimes" -Kind "info" -Buttons @("OK") `
            -Message "Downloading $($planIds.Count) runtimes in the background:`r`n`r`n$bullets`r`n`r`nYou can keep using Rebar - you will be notified when the download finishes.")
    }
    Update-RuntimeSdkStatus $App
}

function Complete-RuntimeFetch($App) {
    # Poll tick: the download ended. Checks each requested runtime and presents a clean summary.
    if ($null -eq $App.RuntimeFetch -or -not $App.RuntimeFetch.HasExited) { return }
    $p = $App.RuntimeFetch
    $App.RuntimeFetch = $null
    $code = -1
    try { $code = [int]$p.ExitCode } catch { }
    $requested = @($App.RuntimeFetchIds | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
    $App.RuntimeFetchIds = @()
    $tail = ""
    $errLines = New-Object System.Collections.Generic.List[string]
    foreach ($f in @([string]$App.RuntimeFetchLog, ([string]$App.RuntimeFetchLog + ".err"))) {
        if ($f -ne "" -and [IO.File]::Exists($f)) {
            # Tail only: a full fetch log on the UI thread stalls the window before the dialog.
            $allLines = @(Get-Content -LiteralPath $f -Tail 40 -ErrorAction SilentlyContinue)
            foreach ($ln in $allLines) {
                if ($ln -match 'ERROR|exited with [^0]|failed verification|Could not download|not writable|Not enough disk') {
                    $errLines.Add($ln.Trim())
                }
            }
            $tail += (($allLines | Select-Object -Last 20) -join "`r`n") + "`r`n"
        }
    }
    # File presence is enough to decide Ready / Failed. get-runtimes.ps1 -Status is a child
    # PowerShell of a few seconds and used to freeze the whole window before this dialog.
    Update-RuntimeSdkStatus $App
    # The buttons now: grayed out and installed for what arrived, before the dialog below waits for a click.
    try { Update-UpscalingAddonsPanel $App } catch { }
    try { Update-FrameGenAddonsPanel $App } catch { }
    $byId = @{}
    foreach ($it in @($App.RuntimeSdks.Items)) { $byId[[string]$it.Id] = $it }
    $installed = New-Object System.Collections.Generic.List[string]
    $failed = New-Object System.Collections.Generic.List[string]
    foreach ($rid in $requested) {
        $item = if ($byId.ContainsKey($rid)) { $byId[$rid] } else { $null }
        if ($null -ne $item -and [bool]$item.Present) { $installed.Add($rid) }
        else { $failed.Add($rid) }
    }
    if ($code -eq 0 -and $failed.Count -eq 0) {
        if ($installed.Count -eq 1) {
            $single = Get-RuntimeShortLabel $installed[0]
            Set-Status $App "$single is ready." "ok"
            [void](Show-RebarDialog -Title "Runtime Ready" -Kind "info" -Buttons @("OK") `
                -Message "$single has been installed and is ready for your next launch.")
        } elseif ($installed.Count -gt 1) {
            $bullets = Format-RuntimeBulletList $installed.ToArray()
            Set-Status $App "Downloaded $($installed.Count) runtimes." "ok"
            [void](Show-RebarDialog -Title "Runtimes Ready" -Kind "info" -Buttons @("OK") `
                -Message "All $($installed.Count) runtimes have been installed and are ready for your next launch:`r`n`r`n$bullets")
        } else {
            Set-Status $App "Runtime download finished." "ok"
            [void](Show-RebarDialog -Title "Runtimes Ready" -Kind "info" -Buttons @("OK") `
                -Message "Your runtimes have been installed and are ready for your next launch.")
        }
    } else {
        $why = switch ($code) {
            3 { "The server could not be reached. Check your internet connection and try again." }
            4 { "A downloaded file failed integrity verification, so it was not installed." }
            5 { "The destination folder is not writable." }
            6 { "There is not enough free disk space." }
            default { "The download ended unexpectedly (code $code)." }
        }
        $details = if ($errLines.Count -gt 0) { ($errLines.ToArray() -join "`r`n") } else { $tail.Trim() }
        if ($installed.Count -gt 0 -and $failed.Count -gt 0) {
            Set-Status $App "Installed $($installed.Count) of $($requested.Count) runtimes ($($failed.Count) failed)." "warn"
            $okList = Format-RuntimeBulletList $installed.ToArray()
            $badList = Format-RuntimeBulletList $failed.ToArray()
            $msg = "$($installed.Count) of $($requested.Count) runtimes were installed, but $($failed.Count) failed:`r`n`r`nInstalled:`r`n$okList`r`n`r`nFailed:`r`n$badList`r`n`r`n$why"
            [void](Show-RebarDialog -Title "Some Runtimes Failed to Download" -Kind "warn" -Buttons @("OK") -Message $msg -Details $details)
        } else {
            $failIds = if ($failed.Count -gt 0) { $failed.ToArray() } else { $requested }
            Set-Status $App "Runtime download failed." "bad"
            $msg = if ($failIds.Count -eq 1) {
                "Could not download $(Get-RuntimeShortLabel $failIds[0]).`r`n`r`n$why"
            } elseif ($failIds.Count -gt 1) {
                "Could not download the following runtimes:`r`n`r`n$(Format-RuntimeBulletList $failIds)`r`n`r`n$why"
            } else {
                "The runtime download did not finish.`r`n`r`n$why"
            }
            [void](Show-RebarDialog -Title "Runtime Download Failed" -Kind "error" -Buttons @("OK") -Message $msg -Details $details)
        }
    }
}

function Invoke-UiRuntimeFetchAll($App, $Control, $Info) {
    Start-RuntimeFetch $App @(Get-RuntimeFetchIds $App.RuntimeSdks)
}

function Invoke-UiRuntimeAddonAction($App, $Control, $Info) {
    # The Runtimes panel's button on an add-on row (OptiScaler, its MFG Unlocker plugin).
    if ($null -eq $Control) { return }
    switch ([string]$Control.Tag) {
        "optiscaler-download" { Invoke-UiOptiScalerDownload $App $null $null }
        "optiscaler-mfg" { Invoke-UiOptiScalerMfg $App }
        "optiscaler-nvidia" { Invoke-UiOptiScalerNvidia $App }
    }
}

function Invoke-UiRuntimeFetchOne($App, $Control, $Info) {
    if ($null -eq $Control -or [string]$Control.Tag -eq "") { return }
    Start-RuntimeFetch $App @([string]$Control.Tag)
}
function Test-ShouldShowRuntimeSdkNotice($App) {
    # Never on its own: a missing DLSS/FSR folder is normal (Fetch on the Tools page gets them)
    # (the Play island shows it). Kept for callers; Show-RuntimeSdkNotice still explains on request.
    $false
}

function Show-RuntimeSdkNotice($App) {
    $App.RuntimeSdksNotified = $true
    Update-RuntimeSdkStatus $App
    $missing = @($App.RuntimeSdks.Missing)
    if ($missing.Count -eq 0) { return }
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("The following runtimes are missing for the selected build:")
    $lines.Add("")
    foreach ($m in $missing) {
        $label = Get-RuntimeShortLabel ([string]$m.Id)
        $desc = Get-RuntimeShortSummary ([string]$m.Id)
        if ($desc -ne "") { $lines.Add("- ${label}: $desc") } else { $lines.Add("- $label") }
    }
    $lines.Add("")
    $lines.Add("You can download them anytime from Build & Tools > Runtimes.")
    [void](Show-RebarDialog -Title "Missing Runtimes" -Kind "info" -Buttons @("OK") -Message ($lines -join "`r`n"))
}

function Test-ShouldPromptRecommended($App) {
    # True once a build is selected, the first time this run: the
    # recommendations queue (Show-RecommendedSettings) then shows only what it has not shown before.
    if ($null -eq $App -or $null -eq $App.Settings) { return $false }
    if ($App.Contains("RecommendationsShown") -and $App.RecommendationsShown) { return $false }
    $exe = [string]$App.Settings.Exe
    $exe -ne "" -and [IO.File]::Exists($exe)
}

function Request-UiRecommendationPrompt($App) {
    # The start-up questions (missing runtimes, profile, ...) never open over the intro or while the launcher is
    # still settling: wait for the intro to be gone (and its fade), the boot to finish and the page to be built,
    # then a short beat, so the first thing seen is the launcher and the question comes onto a calm window.
    if ($null -eq $App -or [bool]$App.Headless -or $null -eq $App.Root) { return }
    if (-not (Test-ShouldPromptRecommended $App)) { return }
    if ($App.Contains("RecommendationPromptTimer") -and $null -ne $App.RecommendationPromptTimer) { return }
    $App.RecommendationPromptTries = 0
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(1200)
    $timer.add_Tick({
            param($sender, $e)
            $a = Get-RebarApp
            if ($null -eq $a) { try { $sender.Stop() } catch { }; return }
            $a.RecommendationPromptTries = [int]$a.RecommendationPromptTries + 1
            $busy = ($null -ne $a.Intro) -or [bool]$a.IntroHeld -or [bool]$a.BootStatusPending -or [bool]$a.StartupUiPending -or [bool]$a.PageLoadBusy
            if ($busy -and [int]$a.RecommendationPromptTries -lt 40) { $sender.Interval = [TimeSpan]::FromMilliseconds(500); return }
            try { $sender.Stop() } catch { }
            $a.RecommendationPromptTimer = $null
            if (Test-ShouldPromptRecommended $a) { Show-RecommendedSettings $a }
        })
    $App.RecommendationPromptTimer = $timer
    $timer.Start()
}

function Get-AppOverride($App, [string]$Key) {
    # Optional App hashtable keys (tests inject script blocks). StrictMode-safe.
    if ($null -eq $App) { return $null }
    if ($App -is [hashtable] -or $App -is [System.Collections.IDictionary]) {
        if (-not $App.ContainsKey($Key)) { return $null }
        return $App[$Key]
    }
    Get-CatalogProp $App $Key $null
}

function Get-UiNvHeapMb($App, $Facts) {
    # The NVIDIA shader heap rebar.exe gets now (Get-NvHeapMb), -1 when not NVIDIA or unknown. Tests
    # inject App.NvHeapProbe; headless without it never runs nv-profile.
    if ($null -eq $Facts -or -not (Test-NvidiaGpu ([string]$Facts.Gpu))) { return -1 }
    $probe = Get-AppOverride $App "NvHeapProbe"
    if ($null -ne $probe) { return [int](& $probe) }
    if ($App.Headless) { return -1 }
    Get-NvHeapMb ([string]$App.Settings.Exe)
}

function Set-UiNvShaderHeap($App, [int]$Mb) {
    # Sets the NVIDIA driver shader heap for rebar.exe to $Mb MiB (`nv-profile --mb`), or back to the
    # driver's default for $Mb 0 (`nv-profile --remove`), elevated: Windows asks for administrator
    # rights. Then reads it back. True when it now is what was asked.
    $exe = [string]$App.Settings.Exe
    if ($exe -eq "" -or -not [IO.File]::Exists($exe)) { return $false }
    $argv = @("nv-profile")
    $line = Get-ToolCommandLine $exe "nv-profile" ""
    $setter = Get-AppOverride $App "NvHeapSetter"
    if ($null -ne $setter) { $App.Opened.Add("elevated: $line"); [void](& $setter $Mb) }
    elseif ($App.Headless) { $App.Opened.Add("elevated: $line"); return $true }
    else {
        try {
            [void](Start-Process -FilePath $exe -ArgumentList $argv -Verb RunAs -WindowStyle Hidden -Wait -PassThru)
        } catch {
            Set-Status $App "Shader heap not changed: the administrator prompt was declined." "warn"
            return $false
        }
    }
    $now = Get-UiNvHeapMb $App (Get-HardwareFacts)
    $done = if ($Mb -gt 0) { $now -ge $Mb } else { $now -eq 0 }
    if ($done) { Set-Status $App "NVIDIA shader heap is now $(Get-NvHeapText $now)." "ok"; return $true }
    $nowText = if ($now -ge 0) { Get-NvHeapText $now } else { "unknown" }
    Set-Status $App "Shader heap not changed (it is $nowText). From an administrator PowerShell: $line" "bad"
    $false
}

function Update-ShaderHeapPanel($App) {
    # Fills Game Settings > Shader heap: the heap now, the recommendation, the size choices.
    if (-not $App.El.ContainsKey("ShaderHeapPanel")) { return }
    $e = $App.El
    $facts = Get-HardwareFacts
    $exe = [string]$App.Settings.Exe
    $hasExe = $exe -ne "" -and [IO.File]::Exists($exe)
    $options = @(Get-ShaderHeapOptions (Get-Reference) $facts.VramGb)
    $rec = $options | Where-Object { $_.Recommended } | Select-Object -First 1
    $now = if ($hasExe) { Get-UiNvHeapMb $App $facts } else { -1 }
    $view = Get-ShaderHeapView ([string]$facts.Gpu) ([double]$facts.VramGb) $now $rec $hasExe
    $App.ShaderHeapView = $view
    $e.ShaderHeapNow.Text = $view.Now
    $brush = switch ($view.Kind) { "ok" { "Ok" } "warn" { "Bad" } default { "Text" } }
    $b = $e.ShaderHeapNow.TryFindResource($brush)
    if ($null -ne $b) { $e.ShaderHeapNow.Foreground = $b }
    $e.ShaderHeapRecommended.Text = $view.Recommended
    $e.ShaderHeapNote.Text = $view.Note
    $prevLoading = [bool]$App.Loading
    $App.Loading = $true
    try {
        $e.ShaderHeapPicker.Items.Clear()
        $pick = $null
        foreach ($o in $options) {
            $item = New-Object System.Windows.Controls.ComboBoxItem
            $item.Content = $o.Label
            $item.Tag = [int]$o.Mb
            [void]$e.ShaderHeapPicker.Items.Add($item)
            if ($now -ge 0 -and [int]$o.Mb -eq $now -and $now -ge [int]$(if ($null -ne $rec) { $rec.Mb } else { 0 })) { $pick = $item }
        }
        if ($null -eq $pick) {
            foreach ($item in @($e.ShaderHeapPicker.Items)) { if ($null -ne $rec -and [int]$item.Tag -eq [int]$rec.Mb) { $pick = $item } }
        }
        if ($null -ne $pick) { $e.ShaderHeapPicker.SelectedItem = $pick } elseif ($e.ShaderHeapPicker.Items.Count -gt 0) { $e.ShaderHeapPicker.SelectedIndex = 0 }
    } finally { $App.Loading = $prevLoading }
    $e.ShaderHeapPicker.IsEnabled = [bool]$view.CanApply
    $e.ShaderHeapApply.IsEnabled = [bool]$view.CanApply
}

function Invoke-UiShaderHeapApply($App, $Control, $Info) {
    $item = $App.El.ShaderHeapPicker.SelectedItem
    if ($null -eq $item) { Set-Status $App "Pick a shader heap size first." "warn"; return }
    $mb = [int]$item.Tag
    $view = $App.ShaderHeapView
    if ($null -ne $view -and -not [bool]$view.CanApply) { Set-Status $App ([string]$view.Note) "warn"; return }
    [void](Set-UiNvShaderHeap $App $mb)
    Update-ShaderHeapPanel $App
}

# ---------------------------------------------------------------- frame generation add-ons (Frame gen category)

function Get-FrameGenAddonsPageKey { "frame-generation" }

function Get-UiRebarExeDir($App) {
    $exe = [string]$App.Settings.Exe
    if ($exe -eq "" -or -not [IO.File]::Exists($exe)) { return "" }
    [IO.Path]::GetDirectoryName($exe)
}

function Get-UpscalingAddonsPageKey { "upscaling" }

function Get-RuntimeItemById($App, [string]$Id) {
    try {
        if ($null -eq $App.RuntimeSdks) { Update-RuntimeSdkStatus $App }
        return @($App.RuntimeSdks.Items | Where-Object { [string]$_.Id -eq $Id }) | Select-Object -First 1
    } catch { return $null }
}

function Update-UpscalingAddonsPanel($App) {
    $e = $App.El
    if (-not $e.ContainsKey("UpscalingAddonsPanel")) { return }
    $haveDir = (Get-UiRebarExeDir $App) -ne ""
    $nr = Get-RuntimeItemById $App "dlss-nr"
    $nrc = Get-RuntimeItemById $App "dlss-nr-compat"
    $rr = Get-RuntimeItemById $App "dlss-rr"
    $i8 = Get-RuntimeItemById $App "dlss-int8"
    $xe = Get-RuntimeItemById $App "xess"

    if ($e.ContainsKey("UpscalingDlssNrText")) {
        $parts = New-Object System.Collections.Generic.List[string]
        if ($null -ne $nr -and $nr.Present) { $parts.Add("RTX 50 signed ready") }
        if ($null -ne $nrc -and $nrc.Present) { $parts.Add("RTX 20/30/40 openNR ready") }
        $e.UpscalingDlssNrText.Text = if ($parts.Count -gt 0) { ($parts -join "  $(Get-Dot)  ") } else { "Not downloaded" }
        $nrTip = @()
        if ($null -ne $nr -and $nr.Present) { $nrTip += [string]$nr.Where }
        if ($null -ne $nrc -and $nrc.Present) { $nrTip += [string]$nrc.Where }
        $e.UpscalingDlssNrText.ToolTip = if ($nrTip.Count -gt 0) { $nrTip -join "`n" } else { "About 745 MB. Pick the download for this GPU, then turn Neural Rendering on below." }
        $e.UpscalingDlssNrText.Foreground = Get-UiBrush $App $(if ($parts.Count -gt 0) { "Ok" } else { "Muted" })
    }
    if ($e.ContainsKey("UpscalingDlssNrFetch")) { $e.UpscalingDlssNrFetch.IsEnabled = $haveDir -and ($null -eq $nr -or -not $nr.Present) }
    if ($e.ContainsKey("UpscalingDlssNrCompatFetch")) { $e.UpscalingDlssNrCompatFetch.IsEnabled = $haveDir -and ($null -eq $nrc -or -not $nrc.Present) }
    if ($e.ContainsKey("UpscalingDlssRrText")) {
        $e.UpscalingDlssRrText.Text = if ($null -eq $rr) { "Not checked" } elseif ($rr.Present) { "Installed" } else { "Not installed" }
        $e.UpscalingDlssRrText.ToolTip = if ($null -ne $rr -and $rr.Present) { [string]$rr.Where } else { "Download for DLSS Ray Reconstruction" }
        $e.UpscalingDlssRrText.Foreground = Get-UiBrush $App $(if ($null -ne $rr -and $rr.Present) { "Ok" } else { "Muted" })
    }
    if ($e.ContainsKey("UpscalingDlssRrFetch")) { $e.UpscalingDlssRrFetch.IsEnabled = $haveDir -and ($null -eq $rr -or -not $rr.Present) }
    if ($e.ContainsKey("UpscalingDlssInt8Text")) {
        $e.UpscalingDlssInt8Text.Text = if ($null -eq $i8) { "Not checked" } elseif ($i8.Present) { "Installed" } else { "Not installed" }
        $e.UpscalingDlssInt8Text.ToolTip = if ($null -ne $i8 -and $i8.Present) { [string]$i8.Where } else { "Optional INT8 acceleration for RTX 20/30" }
        $e.UpscalingDlssInt8Text.Foreground = Get-UiBrush $App $(if ($null -ne $i8 -and $i8.Present) { "Ok" } else { "Muted" })
    }
    if ($e.ContainsKey("UpscalingDlssInt8Fetch")) { $e.UpscalingDlssInt8Fetch.IsEnabled = $haveDir -and ($null -eq $i8 -or -not $i8.Present) }
    if ($e.ContainsKey("UpscalingXessText")) {
        $e.UpscalingXessText.Text = if ($null -eq $xe) { "Not checked" } elseif ($xe.Present) { "Installed" } else { "Not installed" }
        $e.UpscalingXessText.ToolTip = if ($null -ne $xe -and $xe.Present) { [string]$xe.Where } else { "Download for Intel XeSS" }
        $e.UpscalingXessText.Foreground = Get-UiBrush $App $(if ($null -ne $xe -and $xe.Present) { "Ok" } else { "Muted" })
    }
    if ($e.ContainsKey("UpscalingXessFetch")) { $e.UpscalingXessFetch.IsEnabled = $haveDir -and ($null -eq $xe -or -not $xe.Present) }
    Update-UiFetchButtons $App
    Update-NeuralRenderingRows $App
}

function Update-UiFetchButtons($App) {
    # The Download buttons of the Upscaling and Frame gen pages: grayed out and reading "... installed" once the runtime
    # is there, grayed out and reading "Downloading..." while it downloads, else the button as it was made.
    $e = $App.El
    if (-not $App.ContainsKey("FetchButtonText") -or $null -eq $App["FetchButtonText"]) { $App["FetchButtonText"] = @{} }
    $haveDir = (Get-UiRebarExeDir $App) -ne ""
    $busy = @()
    if ($null -ne $App.RuntimeFetch -and -not $App.RuntimeFetch.HasExited) { $busy = @($App.RuntimeFetchIds | ForEach-Object { [string]$_ }) }
    foreach ($name in @("UpscalingDlssNrFetch", "UpscalingDlssNrCompatFetch", "UpscalingDlssRrFetch", "UpscalingDlssInt8Fetch", "UpscalingXessFetch",
            "FrameGenMfgFetch", "FrameGenStreamlineFetch", "FrameGenLatewarpFetch", "FrameGenXessFetch")) {
        if (-not $e.ContainsKey($name)) { continue }
        $b = $e[$name]
        $id = [string]$b.Tag
        if ($id -eq "") { continue }
        if (-not $App["FetchButtonText"].ContainsKey($name)) { $App["FetchButtonText"][$name] = [string]$b.Content }
        $idle = [string]$App["FetchButtonText"][$name]
        $item = Get-RuntimeItemById $App $id
        if ($null -ne $item -and [bool]$item.Present) {
            $what = ($idle -replace '^Download\s*', '').Trim()
            $b.Content = if ($what -eq "") { "Installed" } else { "$what installed" }
            $b.IsEnabled = $false
        } elseif ($busy -contains $id) {
            $b.Content = "Downloading..."
            $b.IsEnabled = $false
        } else {
            $b.Content = $idle
            $b.IsEnabled = $haveDir
        }
    }
}

function Get-UiNeuralRenderingChoice($App) {
    if ($null -ne $App.GameF1Controls -and $App.GameF1Controls.ContainsKey("ini:neural_rendering")) {
        return [string](Get-GameSettingValue $App.GameF1Controls["ini:neural_rendering"])
    }
    if ($null -ne $App.IniValues -and $App.IniValues.ContainsKey("neural_rendering")) { return [string]$App.IniValues["neural_rendering"] }
    ""
}

function Set-UiGameSettingRowEnabled($App, [string]$Key, [bool]$On, [string]$OffHint) {
    if ($null -eq $App.GameF1Controls -or -not $App.GameF1Controls.ContainsKey($Key)) { return }
    $entry = $App.GameF1Controls[$Key]
    $entry.Grid.IsEnabled = $On
    $entry.Grid.Opacity = $(if ($On) { 1.0 } else { 0.55 })
    if (-not $On) { $entry.Grid.ToolTip = $OffHint } else { $entry.Grid.ToolTip = $null }
}

function Get-UiGameSettingChoice($App, [string]$Key) {
    if ($null -ne $App.GameF1Controls -and $App.GameF1Controls.ContainsKey($Key)) {
        return [string](Get-GameSettingValue $App.GameF1Controls[$Key])
    }
    if ($Key.StartsWith("ini:") -and $null -ne $App.IniValues) {
        $ini = $Key.Substring(4)
        if ($App.IniValues.ContainsKey($ini)) { return [string]$App.IniValues[$ini] }
    }
    if ($null -ne $App.Settings) { return [string](Get-SwitchValue $App.Settings $Key) }
    ""
}

function Update-NeuralRenderingRows($App) {
    # vodka leaves Neural Rendering resolution, Frame Warp reach, and upscaler mode/sharpening
    # alone until the setting they depend on is on.
    if ($null -eq $App.GameF1Controls) { return }
    $nrOn = (Get-UiNeuralRenderingChoice $App) -eq "on"
    Set-UiGameSettingRowEnabled $App "ini:neural_rendering_scale" $nrOn "Turn on Neural Rendering first."
    $warpOn = (Get-UiGameSettingChoice $App "ini:frame_warp") -eq "on"
    Set-UiGameSettingRowEnabled $App "REBAR_FRAME_WARP_MAX_DEG" $warpOn "Turn on Reflex 2 Frame Warp first."
    $up = (Get-UiGameSettingChoice $App "REBAR_UPSCALER").ToLowerInvariant()
    $upOn = $up -eq "" -or $up -eq "dlss" -or $up -eq "fsr" -or $up -eq "xess" -or $up -eq "1" -or $up -eq "2" -or $up -eq "3" -or $up -eq "4"
    Set-UiGameSettingRowEnabled $App "REBAR_UPSCALER_SCALE" $upOn "Choose DLSS, FSR or XeSS to adjust this."
    Set-UiGameSettingRowEnabled $App "REBAR_SHARPENING" $upOn "Choose DLSS, FSR or XeSS to adjust this."
    Set-UiGameSettingRowEnabled $App "REBAR_SHARPENER" $upOn "Choose DLSS, FSR or XeSS to adjust this."
}

function Update-ShaderReplacePanel($App) {
    $e = $App.El
    if (-not $e.ContainsKey("ShaderReplacePanel")) { return }
    $dir = ""
    if ($App.Settings.Contains("ShaderReplaceDir")) { $dir = ([string]$App.Settings.ShaderReplaceDir).Trim() }
    if ($e.ContainsKey("ShaderReplaceText")) {
        if ($dir -eq "") {
            $e.ShaderReplaceText.Text = "Built-in folder"
            $e.ShaderReplaceText.ToolTip = "Rebar's own shader replacements"
            $e.ShaderReplaceText.Foreground = Get-UiBrush $App "Ok"
        } elseif ([IO.Directory]::Exists($dir)) {
            $e.ShaderReplaceText.Text = "Custom folder ready"
            $e.ShaderReplaceText.ToolTip = $dir
            $e.ShaderReplaceText.Foreground = Get-UiBrush $App "Ok"
        } else {
            $e.ShaderReplaceText.Text = "Custom folder missing"
            $e.ShaderReplaceText.ToolTip = $dir
            $e.ShaderReplaceText.Foreground = Get-UiBrush $App "Bad"
        }
    }
    if ($e.ContainsKey("ShaderReplaceClear")) { $e.ShaderReplaceClear.IsEnabled = $dir -ne "" }
}

function Invoke-UiShaderReplaceBrowse($App, $Control, $Info) {
    $pick = Get-AppOverride $App "PickFolder"
    $chosen = ""
    if ($null -ne $pick) { $chosen = [string](& $pick "ShaderReplace") }
    elseif (-not $App.Headless) {
        $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
        $dlg.Description = "Shader replacements folder"
        if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $chosen = [string]$dlg.SelectedPath }
    }
    $chosen = Format-FolderPath $chosen
    if ($chosen -eq "" -or -not (Test-FullFolderPath $chosen)) { return }
    $App.Settings.ShaderReplaceDir = $chosen
    Save-AppSettings $App
    Update-ShaderReplacePanel $App
    Set-Status $App "Shader replacements folder set." "ok"
}

function Invoke-UiShaderReplaceClear($App, $Control, $Info) {
    $App.Settings.ShaderReplaceDir = ""
    Save-AppSettings $App
    Update-ShaderReplacePanel $App
    Set-Status $App "Shader replacements use the built-in folder." "ok"
}

function Restore-UiWindowPlacement($App) {
    if ($App.Headless -or $null -eq $App.Window) { return }
    $s = $App.Settings
    if ($s.Contains("RememberWindowState") -and [bool]$s.RememberWindowState) {
        $w = [double]$s.WindowWidth; $h = [double]$s.WindowHeight
        if ($w -ge 800 -and $h -ge 500) {
            $App.Window.WindowStartupLocation = [System.Windows.WindowStartupLocation]::Manual
            $App.Window.Left = [double]$s.WindowLeft
            $App.Window.Top = [double]$s.WindowTop
            $App.Window.Width = $w
            $App.Window.Height = $h
        }
        if ([bool]$s.WindowMaximized) { $App.Window.WindowState = [System.Windows.WindowState]::Maximized }
    }
    if ([bool]$s.StartMaximized) { $App.Window.WindowState = [System.Windows.WindowState]::Maximized }
}

function Save-UiWindowPlacement($App) {
    if ($App.Headless -or $null -eq $App.Window) { return }
    if (-not $App.Settings.Contains("RememberWindowState") -or -not [bool]$App.Settings.RememberWindowState) { return }
    $max = [string]$App.Window.WindowState -eq "Maximized"
    $App.Settings.WindowMaximized = $max
    $box = if ($max) { $App.Window.RestoreBounds } else { New-Object System.Windows.Rect $App.Window.Left, $App.Window.Top, $App.Window.Width, $App.Window.Height }
    if ($box.Width -ge 800 -and $box.Height -ge 500) {
        $App.Settings.WindowLeft = [double]$box.Left
        $App.Settings.WindowTop = [double]$box.Top
        $App.Settings.WindowWidth = [double]$box.Width
        $App.Settings.WindowHeight = [double]$box.Height
    }
}

function Invoke-UiAutoRuntimesBeforeLaunch($App) {
    # vodka's Install runtimes automatically: fetch what this launch needs, except the experimental NR weights.
    if (-not $App.Settings.Contains("AutoRuntimes") -or -not [bool]$App.Settings.AutoRuntimes) { return $true }
    try { Update-RuntimeSdkStatus $App } catch { return $true }
    $launchEnv = Get-GameEnvironment $App.Settings $App.Folders
    $need = @()
    try { $need = @(Get-RuntimeLaunchWarnings $App.RuntimeSdks $launchEnv) } catch { $need = @() }
    $exp = Get-ExperimentalRuntimeIds
    $ids = @($need | ForEach-Object { [string]$_.Item.Id } | Where-Object { (Get-FetchableRuntimeIds) -contains $_ -and $exp -notcontains $_ } | Select-Object -Unique)
    if ($ids.Count -eq 0) { return $true }
    Start-RuntimeFetch $App $ids
    if ($App.Headless) { return $true }
    Set-Status $App "Downloading the runtimes this launch needs. Play again when the download finishes." "info"
    $false
}

function Update-FrameGenAddonsPanel($App) {
    # What is beside the selected rebar.exe / %LOCALAPPDATA%\rebar: Universal MFG-Unlocker 1.7.3,
    # Streamline, Reflex 2 Frame Warp, Intel XeSS 3.0.2 FG, and optional OptiScaler.
    $e = $App.El
    if (-not $e.ContainsKey("FrameGenAddonsPanel")) { return }
    $dir = Get-UiRebarExeDir $App
    $rebarHomeDir = Get-AppOverride $App "RebarHome"
    $found = Find-FrameGenAddons $dir $(if ($null -ne $rebarHomeDir) { [string]$rebarHomeDir } else { "" })
    $App.FrameGenAddons = $found
    $text = Get-FrameGenAddonsText $found
    $e.FrameGenOptiText.Text = if ([string]$found.OptiScaler -eq "") { "Not installed" } else { "Installed" }
    $e.FrameGenOptiText.ToolTip = [string]$text.OptiScaler
    $e.FrameGenOptiText.Foreground = Get-UiBrush $App $(if ([string]$found.OptiScaler -eq "") { "Muted" } else { "Ok" })
    $customMfg = if ($App.Settings.Contains("MfgUnlockerPath")) { ([string]$App.Settings.MfgUnlockerPath).Trim() } else { "" }
    if ($customMfg -ne "") {
        $mfgOk = [IO.File]::Exists($customMfg)
        $e.FrameGenMfgText.Text = if ($mfgOk) { "Custom file ready" } else { "Custom file missing" }
        $e.FrameGenMfgText.ToolTip = $customMfg
        $e.FrameGenMfgText.Foreground = Get-UiBrush $App $(if ($mfgOk) { "Ok" } else { "Bad" })
    } else {
        $e.FrameGenMfgText.Text = if ([string]$found.Mfg -eq "") { "Not found" } else { "Ready" }
        $e.FrameGenMfgText.ToolTip = [string]$text.Mfg
        $e.FrameGenMfgText.Foreground = Get-UiBrush $App $(if ([string]$found.Mfg -eq "") { "Muted" } else { "Ok" })
    }
    if ($e.ContainsKey("FrameGenMfgClear")) {
        $e.FrameGenMfgClear.Visibility = if ($customMfg -ne "") { "Visible" } else { "Collapsed" }
    }
    $sl = Get-RuntimeItemById $App "streamline"
    $lw = Get-RuntimeItemById $App "dlss-latewarp"
    $xe = Get-RuntimeItemById $App "xess"
    $e.FrameGenStreamlineText.Text = if ($null -eq $sl) { "Not checked" } elseif ($sl.Present) { "Installed" } else { "Not installed" }
    $e.FrameGenStreamlineText.ToolTip = if ($null -ne $sl -and $sl.Present) { [string]$sl.Where } else { "Needed for DLSS Frame Generation" }
    $e.FrameGenStreamlineText.Foreground = Get-UiBrush $App $(if ($null -ne $sl -and $sl.Present) { "Ok" } else { "Muted" })
    if ($e.ContainsKey("FrameGenLatewarpText")) {
        $e.FrameGenLatewarpText.Text = if ($null -eq $lw) { "Not checked" } elseif ($lw.Present) { "Installed" } else { "Not installed" }
        $e.FrameGenLatewarpText.ToolTip = if ($null -ne $lw -and $lw.Present) { [string]$lw.Where } else { "Download for Reflex 2 Frame Warp" }
        $e.FrameGenLatewarpText.Foreground = Get-UiBrush $App $(if ($null -ne $lw -and $lw.Present) { "Ok" } else { "Muted" })
    }
    if ($e.ContainsKey("FrameGenXessText")) {
        $e.FrameGenXessText.Text = if ($null -eq $xe) { "Not checked" } elseif ($xe.Present) { "Installed" } else { "Not installed" }
        $e.FrameGenXessText.ToolTip = if ($null -ne $xe -and $xe.Present) { [string]$xe.Where } else { "Download for XeSS Frame Generation" }
        $e.FrameGenXessText.Foreground = Get-UiBrush $App $(if ($null -ne $xe -and $xe.Present) { "Ok" } else { "Muted" })
    }
    if ($e.FrameGenOptiMultiplier.Items.Count -eq 0) {
        foreach ($m in 1, 2, 3, 4, 5, 6) {
            $item = New-Object System.Windows.Controls.ComboBoxItem
            $item.Content = $(if ($m -eq 1) { "1x (off)" } else { "${m}x" }); $item.Tag = $m
            [void]$e.FrameGenOptiMultiplier.Items.Add($item)
        }
    }
    $want = Get-FrameGenMultiplierFromIni $found.Ini 6
    if ($want -lt 1) { $want = 6 }
    foreach ($item in @($e.FrameGenOptiMultiplier.Items)) { if ([int]$item.Tag -eq $want) { $e.FrameGenOptiMultiplier.SelectedItem = $item } }
    if ($null -eq $e.FrameGenOptiMultiplier.SelectedItem) { $e.FrameGenOptiMultiplier.SelectedIndex = 0 }
    $haveDir = $dir -ne ""
    $haveOpti = [string]$found.OptiScaler -ne ""
    $e.FrameGenOptiInstall.IsEnabled = $haveDir
    if ($e.ContainsKey("FrameGenOptiDownload")) { $e.FrameGenOptiDownload.IsEnabled = $haveDir -and -not [bool]$App.OptiScalerBusy; $e.FrameGenOptiDownload.Content = if ($haveOpti) { "Update OptiScaler" } else { "Download OptiScaler" } }
    $e.FrameGenOptiSetup.IsEnabled = $haveOpti
    $e.FrameGenOptiMultiplier.IsEnabled = $haveOpti
    $e.FrameGenOptiRemove.IsEnabled = $haveOpti
    $e.FrameGenMfgRemove.IsEnabled = [string]$found.Mfg -ne ""
    $e.FrameGenMfgFetch.IsEnabled = $haveDir -and [string]$found.Mfg -eq ""
    $e.FrameGenStreamlineFetch.IsEnabled = $haveDir -and ($null -eq $sl -or -not $sl.Present)
    if ($e.ContainsKey("FrameGenLatewarpFetch")) { $e.FrameGenLatewarpFetch.IsEnabled = $haveDir -and ($null -eq $lw -or -not $lw.Present) }
    if ($e.ContainsKey("FrameGenXessFetch")) { $e.FrameGenXessFetch.IsEnabled = $haveDir -and ($null -eq $xe -or -not $xe.Present) }
    $notes = New-Object System.Collections.Generic.List[string]
    if (-not $haveDir) { $notes.Add("Select a build on Play.") }
    if ([string]$text.Other -ne "") { $notes.Add("Another mod is using the graphics proxy.") }

    if ($haveOpti -and [string]$found.Route -eq "streamline") { $notes.Add("Leave DLSS frame generation at 2x. Press Insert in-game for OptiScaler.") }
    if ($haveOpti) { $needs = Get-OptiScalerNeedsText $found ([string]$found.ExeDir); if ($needs -ne "") { $notes.Add($needs) } }
    if ($haveOpti -and $null -ne $found.Ini -and [bool]$found.Ini.PresetOverride) { $notes.Add("OptiScaler is overriding the DLSS preset, which can cause surface shimmer. Click Configure OptiScaler to restore automatic selection.") }
    $e.FrameGenAddonsNote.Text = ($notes -join " ")
    Update-UiFetchButtons $App
}

function Invoke-UiMfgUnlockerBrowse($App, $Control, $Info) {
    $pick = Get-AppOverride $App "PickFile"
    $chosen = ""
    if ($null -ne $pick) { $chosen = [string](& $pick "MfgUnlocker") }
    elseif (-not $App.Headless) {
        $dlg = New-Object Microsoft.Win32.OpenFileDialog
        $dlg.Title = "Select MFGUnlocker.dll (or custom MFG unlocker DLL)"
        $dlg.Filter = "DLL files (*.dll)|*.dll|All files (*.*)|*.*"
        if ($dlg.ShowDialog() -eq $true) { $chosen = [string]$dlg.FileName }
    }
    if ($chosen -eq "") { return }
    $App.Settings.MfgUnlockerPath = $chosen
    Save-RebarSettings $App.Settings (Get-RebarPaths $App.Folders).SettingsPath
    Update-FrameGenAddonsPanel $App
    Set-Status $App "Custom MFG-Unlocker selected." "ok"
}

function Invoke-UiMfgUnlockerClear($App, $Control, $Info) {
    $App.Settings.MfgUnlockerPath = ""
    Save-RebarSettings $App.Settings (Get-RebarPaths $App.Folders).SettingsPath
    Update-FrameGenAddonsPanel $App
    Set-Status $App "Cleared custom MFG-Unlocker path; auto-detection restored." "ok"
}

function Test-UiAddonsChangeAllowed($App, [string]$What) {
    # Not while the game runs: Windows holds the loaded DLLs, and the game reads them at start only.
    $running = @()
    try { $running = @(Get-RunningRuntimeProcesses) } catch { }
    if ($running.Count -eq 0) { return $true }
    [void](Show-RebarDialog -Title "Close the game first" -Kind "warn" -Buttons @("OK") -Message "The game is currently running. Close it first, then $What.")
    $false
}

function Invoke-UiOptiScalerInstall($App, $Control, $Info) {
    $dir = Get-UiRebarExeDir $App
    if ($dir -eq "") { Set-Status $App "Select a build on Play first before installing OptiScaler." "warn"; return }
    if (-not (Test-UiAddonsChangeAllowed $App "install OptiScaler")) { return }
    $pick = Get-AppOverride $App "PickFolder"
    $source = ""
    if ($null -ne $pick) { $source = [string](& $pick "OptiScaler") }
    elseif (-not $App.Headless) {
        $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
        try {
            $dlg.Description = "Select the folder an OptiScaler release was unpacked to"
            $dlg.ShowNewFolderButton = $false
            if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $source = $dlg.SelectedPath }
        } finally { $dlg.Dispose() }
    }
    if ($source -eq "") { return }
    $r = Install-OptiScaler $source $dir
    if (-not $r.Ok) { [void](Show-RebarDialog -Title "OptiScaler not installed" -Kind "warn" -Buttons @("OK") -Message $r.Message); Update-FrameGenAddonsPanel $App; return }
    Set-UiOptiScalerRebarSettings $App
    Update-FrameGenAddonsPanel $App
    $answer = Show-RebarDialog -Title "OptiScaler installed" -Kind "question" -Buttons @("Set up OptiScaler", "Later") `
        -Message "$($r.Message)`r`n`r`nSet up OptiScaler for Rebar now ($([string]$App.El.FrameGenOptiMultiplier.SelectedItem.Content), with Rebar's DLSS frame generation at 2x)? This also downloads the Streamline files and MFG Unlocker it needs."
    if ($answer -eq "Set up OptiScaler") { Invoke-UiOptiScalerSetup $App $null $null }
    Set-Status $App "OptiScaler installed." "ok"
}

function Set-UiOptiScalerRebarSettings($App) {
    # The Rebar side: Rebar's frame generator is DLSS (Streamline) at 2x: FGInput=DLSSG follows the game's DLSS-G, so it is the request OptiScaler
    # multiplies to its own multiplier (up to 6x), and MFG Unlocker is loaded by OptiScaler as a plugin, not by Rebar as well.
    try {
        Set-SwitchValue $App.Settings "REBAR_FRAME_GENERATOR" "dlss"
        $up = Get-SwitchValue $App.Settings "REBAR_UPSCALER"
        if ($up -eq "" -or $up -eq "off" -or $up -eq "0") { Set-SwitchValue $App.Settings "REBAR_UPSCALER" "dlss" }
        Set-SwitchValue $App.Settings "REBAR_FRAME_GENERATION" "2x"
        if ((Get-SwitchValue $App.Settings "REBAR_MFG_UNLOCKER") -ne "") { Set-SwitchValue $App.Settings "REBAR_MFG_UNLOCKER" "" }
        Save-AppSettings $App
        try { Set-SwitchGrid $App } catch { }
        # The Frame gen page's rows (Frame generation, Frame generator) show the new values at once, not only after leaving the page and coming back.
        try {
            if ($null -ne $App.GameF1Controls -and $App.GameF1Controls.Count -gt 0) {
                $App.Loading = $true
                try { Load-GameSettingEntries $App @("REBAR_FRAME_GENERATION", "REBAR_FRAME_GENERATOR", "REBAR_MFG_UNLOCKER") (Get-RecommendedTable $App.Settings) } finally { $App.Loading = $false }
                try { Update-VisibleGameSettingPills $App -Animate } catch { }
            }
        } catch { }
        try { Update-PlayDerived $App } catch { }
    } catch { }
}

function Complete-UiOptiScalerMfg($App, $Result, [string]$ErrorText) {
    $App.OptiScalerMfgBusy = $false
    $ok = $null -ne $Result -and $null -ne $Result.PSObject.Properties["Ok"] -and [bool]$Result.Ok
    $msg = if ($null -ne $Result -and $null -ne $Result.PSObject.Properties["Message"]) { [string]$Result.Message } elseif ($ErrorText -ne "") { $ErrorText } else { "The download did not finish." }
    Update-FrameGenAddonsPanel $App
    try { Update-RuntimeSdkStatus $App } catch { }
    Set-Status $App $msg $(if ($ok) { "ok" } else { "bad" })
}

function Invoke-UiOptiScalerMfg($App) {
    # The Runtimes panel's button for OptiScaler's MFG Unlocker plugin (5x and 6x).
    $dir = Get-UiRebarExeDir $App
    if ($dir -eq "") { Set-Status $App "Select a build on Play first before setting up OptiScaler's MFG Unlocker." "warn"; return }
    if ([bool]$App.OptiScalerMfgBusy) { Set-Status $App "MFG Unlocker is already downloading." "info"; return }
    $fetcher = Get-AppOverride $App "OptiScalerMfgFetch"
    if ($null -ne $fetcher) { Complete-UiOptiScalerMfg $App (& $fetcher $dir) ""; return }
    $App.OptiScalerMfgBusy = $true
    Set-Status $App "Downloading MFG Unlocker for OptiScaler (about 5 MB, checked against its SHA-256)..." "info"
    [void](Start-UiJob $App "optiscaler-mfg" 'param($dir) Install-OptiScalerMfgPlugin $dir' @($dir) "Complete-UiOptiScalerMfg")
}

function Complete-UiOptiScalerNvidia($App, $Result, [string]$ErrorText) {
    $App.OptiScalerNvidiaBusy = $false
    $ok = $null -ne $Result -and $null -ne $Result.PSObject.Properties["Ok"] -and [bool]$Result.Ok
    $msg = if ($null -ne $Result -and $null -ne $Result.PSObject.Properties["Message"]) { [string]$Result.Message } elseif ($ErrorText -ne "") { $ErrorText } else { "The download did not finish." }
    Update-FrameGenAddonsPanel $App
    try { Update-RuntimeSdkStatus $App } catch { }
    Set-Status $App $msg $(if ($ok) { "ok" } else { "bad" })
}

function Invoke-UiOptiScalerNvidia($App) {
    # The Runtimes panel's button for the Streamline DLLs OptiScaler loads from OptiScaler\streamline\.
    $dir = Get-UiRebarExeDir $App
    if ($dir -eq "") { Set-Status $App "Select a build on Play first before setting up Streamline for OptiScaler." "warn"; return }
    if ([bool]$App.OptiScalerNvidiaBusy) { Set-Status $App "Streamline and the NVIDIA DLLs are already being set up." "info"; return }
    $fetcher = Get-AppOverride $App "OptiScalerNvidiaFetch"
    if ($null -ne $fetcher) { Complete-UiOptiScalerNvidia $App (& $fetcher $dir) ""; return }
    $App.OptiScalerNvidiaBusy = $true
    Set-Status $App "Putting Streamline's DLLs in OptiScaler\streamline\ (a download of about 70 MB when Rebar does not have them yet)..." "info"
    [void](Start-UiJob $App "optiscaler-nvidia" 'param($dir) Install-OptiScalerNvidiaFiles $dir' @($dir) "Complete-UiOptiScalerNvidia")
}

function Update-UiOptiScalerPrerequisites($App, [string]$ExeDir, [int]$Multiplier) {
    # What the DLSS and Streamline route needs, done or warned about: Streamline's DLLs in OptiScaler\streamline\, MFG Unlocker
    # as OptiScaler\plugins\MFGUnlocker.asi for 5x and 6x, and Rebar's DLSS frame generation at 2x. Returns the warnings.
    $warn = New-Object System.Collections.Generic.List[string]
    $fetch = New-Object System.Collections.Generic.List[string]
    foreach ($id in "dlss", "streamline") {
        $it = Get-RuntimeItemById $App $id
        if ($null -eq $it -or -not [bool]$it.Present) { $fetch.Add($id) }
    }
    if ($fetch.Count -gt 0) {
        Start-RuntimeFetch $App $fetch.ToArray()
        $warn.Add("Downloading $($fetch -join ', ') (Rebar's runtimes for this setup).")
    }
    # Streamline's DLLs go in OptiScaler\streamline\ with OptiScaler, whatever the multiplier.
    if (@(Get-OptiScalerNvidiaMissing $ExeDir).Count -gt 0 -and -not [bool]$App.OptiScalerNvidiaBusy) {
        $App.OptiScalerNvidiaBusy = $true
        $warn.Add("Streamline's DLLs are being put in OptiScaler\streamline\ (a download of about 70 MB when Rebar does not have them yet).")
        [void](Start-UiJob $App "optiscaler-nvidia" 'param($dir) Install-OptiScalerNvidiaFiles $dir' @($ExeDir) "Complete-UiOptiScalerNvidia")
    }
    if ($Multiplier -ge 2) {
        # MFG Unlocker is part of OptiScaler here (5x and 6x need nothing else): fetched as its plugin when it is not there yet.
        if (-not [IO.File]::Exists((Get-OptiScalerMfgPluginPath $ExeDir)) -and -not [bool]$App.OptiScalerMfgBusy) {
            $App.OptiScalerMfgBusy = $true
            $warn.Add("MFG Unlocker is downloading as OptiScaler's plugin (about 5 MB), which gives 5x and 6x.")
            [void](Start-UiJob $App "optiscaler-mfg" 'param($dir) Install-OptiScalerMfgPlugin $dir' @($ExeDir) "Complete-UiOptiScalerMfg")
        }
    }
    $warn.ToArray()
}

function Invoke-UiOptiScalerDownload($App, $Control, $Info) {
    $dir = Get-UiRebarExeDir $App
    if ($dir -eq "") { Set-Status $App "Select a build on Play first before installing OptiScaler." "warn"; return }
    if (-not (Test-UiAddonsChangeAllowed $App "install OptiScaler")) { return }
    if ([bool]$App.OptiScalerBusy) { Set-Status $App "OptiScaler is already downloading." "info"; return }
    $fetcher = Get-AppOverride $App "OptiScalerFetch"
    if ($null -ne $fetcher) { Complete-UiOptiScalerDownload $App (& $fetcher $dir) ""; return }
    $App.OptiScalerBusy = $true
    if ($App.El.ContainsKey("FrameGenOptiDownload")) { $App.El.FrameGenOptiDownload.IsEnabled = $false }
    Set-Status $App "Downloading OptiScaler from GitHub (about 70 MB, checked against GitHub's SHA-256)..." "info"
    [void](Start-UiJob $App "optiscaler-download" 'param($dir) Install-OptiScalerRelease $dir' @($dir) "Complete-UiOptiScalerDownload")
}

function Complete-UiOptiScalerDownload($App, $Result, [string]$ErrorText) {
    $App.OptiScalerBusy = $false
    $ok = $null -ne $Result -and $null -ne $Result.PSObject.Properties["Ok"] -and [bool]$Result.Ok
    if (-not $ok) {
        $why = if ($null -ne $Result -and $null -ne $Result.PSObject.Properties["Message"]) { [string]$Result.Message } elseif ($ErrorText -ne "") { $ErrorText } else { "The download did not finish." }
        Update-FrameGenAddonsPanel $App
        Set-Status $App "OptiScaler was not installed." "bad"
        [void](Show-RebarDialog -Title "OptiScaler not installed" -Kind "warn" -Buttons @("OK") -Message $why)
        return
    }
    Set-UiOptiScalerRebarSettings $App
    Update-FrameGenAddonsPanel $App
    Update-RuntimeSdkStatus $App
    Invoke-UiOptiScalerSetup $App $null $null ([string]$Result.Message)
}

function Invoke-UiOptiScalerSetup($App, $Control, $Info, [string]$Lead = "") {
    $found = $App.FrameGenAddons
    if ($null -eq $found -or [string]$found.OptiScaler -eq "") { Update-FrameGenAddonsPanel $App; $found = $App.FrameGenAddons }
    if ($null -eq $found -or [string]$found.OptiScaler -eq "") { Set-Status $App "Install OptiScaler first." "warn"; return }
    $item = $App.El.FrameGenOptiMultiplier.SelectedItem
    $mult = if ($null -ne $item) { [int]$item.Tag } else { 2 }
    $ini = [IO.Path]::Combine([string]$found.ExeDir, "OptiScaler.ini")
    try { [void](Set-OptiScalerForRebar $ini $mult) }
    catch { Set-Status $App "Could not write ${ini}: $($_.Exception.Message)" "bad"; return }
    # Rebar's frame generation is DLSS at 2x whatever the multiplier: it is the request OptiScaler answers.
    Set-UiOptiScalerRebarSettings $App
    $warns = @(if ($mult -gt 1) { Update-UiOptiScalerPrerequisites $App ([string]$found.ExeDir) $mult })
    Update-RuntimeSdkStatus $App
    Update-FrameGenAddonsPanel $App
    $lead = if ($Lead -ne "") { "$Lead " } else { "" }
    if ($warns.Count -gt 0) {
        Set-Status $App "${lead}OptiScaler ${mult}x set up (DLSS and Streamline only; Rebar is set to DLSS frame generation at 2x, which OptiScaler multiplies). $($warns -join ' ')" "warn"
        if ($Lead -ne "") { [void](Show-RebarDialog -Title "OptiScaler installed" -Kind "info" -Buttons @("OK") -Message "${Lead}`r`n`r`nOptiScaler is set up for Rebar at ${mult}x, with DLSS frame generation at 2x.`r`n`r`n$($warns -join "`r`n`r`n")") }
        return
    }
    if ($mult -le 1) { Set-Status $App "${lead}OptiScaler frame generation is off." "ok"; return }
    Set-Status $App "${lead}OptiScaler ${mult}x is on (DLSS and Streamline only). Rebar is set to DLSS frame generation at 2x, which it multiplies." "ok"
}

function Invoke-UiOptiScalerRemove($App, $Control, $Info) {
    $dir = Get-UiRebarExeDir $App
    if ($dir -eq "") { return }
    if (-not (Test-UiAddonsChangeAllowed $App "remove OptiScaler")) { return }
    $answer = Show-RebarDialog -Title "Remove OptiScaler" -Kind "question" -Buttons @("Remove", "Cancel") `
        -Message "Remove OptiScaler from this build?"
        -Details $dir
    if ($answer -ne "Remove") { return }
    $gone = @(Remove-OptiScaler $dir)
    Update-FrameGenAddonsPanel $App
    Set-Status $App "OptiScaler removed ($($gone.Count) items)." "ok"
}

function Invoke-UiMfgUnlockerRemove($App, $Control, $Info) {
    $dir = Get-UiRebarExeDir $App
    if (-not (Test-UiAddonsChangeAllowed $App "remove MFG Unlocker")) { return }
    $answer = Show-RebarDialog -Title "Remove MFG Unlocker" -Kind "question" -Buttons @("Remove", "Cancel") `
        -Message "Remove every MFG Unlocker this build can find?"
    if ($answer -ne "Remove") { return }
    $rebarHomeDir = Get-AppOverride $App "RebarHome"
    $gone = @(Remove-MfgUnlocker $dir $(if ($null -ne $rebarHomeDir) { [string]$rebarHomeDir } else { "" }))
    Update-FrameGenAddonsPanel $App
    Set-Status $App "MFG Unlocker removed ($($gone.Count) files)." "ok"
}

function Invoke-UiAddonFetch($App, $Control, $Info) {
    if ($null -eq $Control -or [string]$Control.Tag -eq "") { return }
    Start-RuntimeFetch $App @([string]$Control.Tag)
    Update-FrameGenAddonsPanel $App
}

function Invoke-UiAddonsGuide($App, $Control, $Info) {
    $doc = Find-ReferenceDoc "frame-generation.md" ([string]$App.AppRoot)
    if ($doc -eq "") { [void](Show-RebarDialog -Title "No guide" -Kind "info" -Buttons @("OK") -Message "frame-generation.md is not packed with this launcher."); return }
    Open-UiTextFile $App $doc
}

function Invoke-UiAddonsRefresh($App, $Control, $Info) {
    try { Update-RuntimeSdkStatus $App } catch { }
    Update-FrameGenAddonsPanel $App
    Set-Status $App "Frame generation add-ons checked." "info"
}

# ---------------------------------------------------------------- rebar.exe recommend (Profile card)

function Get-UiRecommendRun($App, [switch]$Apply) {
    # `rebar.exe recommend <game exe> [--apply]` with the launch's environment (so an option the
    # launch fixes is shown as fixed). Tests inject App.RecommendRunner ($Apply -> output text).
    $runner = Get-AppOverride $App "RecommendRunner"
    if ($null -ne $runner) { return [pscustomobject]@{ ExitCode = 0; StdOut = [string](& $runner ([bool]$Apply)); StdErr = ""; TimedOut = $false } }
    if ($App.Headless) { return [pscustomobject]@{ ExitCode = -1; StdOut = ""; StdErr = "headless"; TimedOut = $false } }
    $exe = [string]$App.Settings.Exe
    $game = (Get-RebarPaths $App.Folders).GameExe
    $extra = '"' + $game + '"'
    if ($Apply) { $extra += " --apply" }
    Invoke-RebarToolCapture $exe "recommend" $extra 60000 (Get-GameEnvironment $App.Settings $App.Folders -NoRuntimes)
}

function Invoke-UiRebarRecommend($App, $Control, $Info) {
    $exe = [string]$App.Settings.Exe
    if (($exe -eq "" -or -not [IO.File]::Exists($exe)) -and $null -eq (Get-AppOverride $App "RecommendRunner")) { Set-Status $App "Select a build on Play first." "warn"; return }
    $r = Get-UiRecommendRun $App
    $out = ([string]$r.StdOut).Trim()
    if ($r.TimedOut -or $r.ExitCode -ne 0 -or $out -eq "") {
        [void](Show-RebarDialog -Title "No recommendation" -Kind "warn" -Buttons @("OK") -Message "This build did not return recommended settings (exit $($r.ExitCode)). It may be older than this launcher." -Details ([string]$r.StdErr).Trim())
        return
    }
    $answer = Show-RebarDialog -Title "Recommended settings for this PC" -Kind "question" -Buttons @("Apply", "Cancel") `
        -Message "Suggested in-game settings for this PC, each with its current value and reason. Apply saves them. Options a switch controls are left alone." -Details $out
    if ($answer -ne "Apply") { return }
    if (-not (Test-UiAddonsChangeAllowed $App "apply the recommendation")) { return }
    $done = Get-UiRecommendRun $App -Apply
    if ($done.ExitCode -ne 0) { Set-Status $App "Could not apply the recommendation (exit $($done.ExitCode))." "bad"; return }
    Load-GameSettingsIntoUi $App
    Set-Status $App "Recommended settings saved." "ok"
}

function Invoke-UiShaderHeapRefresh($App, $Control, $Info) {
    Update-ShaderHeapPanel $App
    Set-Status $App "Shader heap: $($App.ShaderHeapView.Now)." $(if ($App.ShaderHeapView.Kind -eq "warn") { "warn" } else { "info" })
}

function Get-UiLaunchWarnings($App) {
    # What a launch should warn of now, in order: the NVIDIA shader heap below the size for this card,
    # the missing runtimes this launch would use (what each costs it, and this PC's recommended frame
    # generation settings when frame generation is hit), then settings that keep the frame generation
    # asked for from working. Each: Id, Title, Message, Details. Worked out afresh on every launch, so
    # a cancelled launch shows whatever still holds next time.
    $out = New-Object System.Collections.Generic.List[object]
    $facts = Get-HardwareFacts
    if (Test-NvidiaGpu ([string]$facts.Gpu)) {
        $heap = Get-RecommendedHeapChoice (Get-Reference) $facts.VramGb
        $w = Get-ShaderHeapWarning ([string]$facts.Gpu) (Get-UiNvHeapMb $App $facts) $heap
        if ($null -ne $w) { $out.Add($w) }
    }
    try {
        Update-RuntimeSdkStatus $App
        $launchEnv = Get-GameEnvironment $App.Settings $App.Folders -NoRuntimes
        $found = @(Get-RuntimeLaunchWarnings $App.RuntimeSdks $launchEnv)
        $w = Get-RuntimeWarning $found $launchEnv $facts
        if ($null -ne $w) { $out.Add($w) }
        $w = Get-FrameGenerationSettingsWarning $launchEnv $facts
        if ($null -ne $w) { $out.Add($w) }
    } catch { }
    $out.ToArray()
}

function Confirm-UiLaunchWarnings($App) {
    # Before a launch: each warning as its own dialog, back to back. Skip (the primary button) goes on
    # to the next; Cancel stops the launch and the warnings left. True = launch.
    $list = @(Get-UiLaunchWarnings $App)
    for ($i = 0; $i -lt $list.Count; $i++) {
        $w = $list[$i]
        $title = if ($list.Count -gt 1) { "$($w.Title) ($($i + 1) of $($list.Count))" } else { [string]$w.Title }
        $answer = Show-RebarDialog -Title $title -Kind "warn" -Buttons @("Skip", "Cancel") `
            -Message ([string]$w.Message + "`r`n`r`nSkip launches anyway with this as it is; Cancel stops the launch.") -Details ([string]$w.Details)
        if ($answer -ne "Skip") {
            Set-Status $App "Launch cancelled at the '$($w.Title)' warning." "warn"
            return $false
        }
    }
    $true
}

function Invoke-UiApplyRecommendedProfile($App, [switch]$Save = $true) {
    # Picks the profile this PC suits (Get-RecommendedProfile over larp's own profiles) with its
    # recommendation as it is now, and on NVIDIA raises the driver shader heap when it is below the
    # recommended size. Returns the dialog text object.
    $ref = Get-Reference
    $facts = Get-HardwareFacts
    $rec = Get-RecommendationText $ref $facts ([string]$App.Settings.Preset) (Get-UiNvHeapMb $App $facts)
    if ($rec.ProfileId -ne "") {
        Set-SettingsPreset $App.Settings $rec.ProfileId
        Set-PlayView $App
        Set-SwitchGrid $App
        if ($App.GameF1Built) { try { Load-GameSettingsIntoUi $App } catch { } }
    }
    Update-HwProbe $App
    if ($Save) { Save-AppSettings $App }
    if ($rec.NeedsHeap) { [void](Set-UiNvShaderHeap $App $rec.Heap.Mb) }
    $rec
}

function Get-SeenRecommendations($App) {
    # The recommendations answered before (Apply or Skip), by Id: "|"-separated in the settings.
    @(([string]$App.Settings.SeenRecommendations) -split '\|' | Where-Object { $_ -ne "" })
}

function Add-SeenRecommendation($App, [string]$Id) {
    $seen = New-Object System.Collections.Generic.List[string]
    foreach ($x in @(Get-SeenRecommendations $App)) { $seen.Add($x) }
    if (-not $seen.Contains($Id)) { $seen.Add($Id) }
    $App.Settings.SeenRecommendations = ($seen.ToArray() -join "|")
}

function Get-UiRecommendations($App, [switch]$All) {
    # What the launcher recommends for this PC now, in the order it asks: the profile that suits it,
    # the NVIDIA shader heap, each missing runtime, each setting of Get-SystemRecommendations the
    # settings hold otherwise. Each: Id (what is recommended, so a different recommendation is a new
    # Id), Kind, Title, Message, Details, ApplyText and what applying needs. -All (the Use
    # recommended buttons) starts with putting every game setting back to the recommendation.
    $out = New-Object System.Collections.Generic.List[object]
    $ref = Get-Reference
    $facts = Get-HardwareFacts
    $s = $App.Settings
    if ($All -and @(Get-CustomSwitchRows $s).Count -gt 0) {
        $names = (@(Get-CustomSwitchRows $s) | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join "`r`n"
        $out.Add([pscustomobject]@{ Id = "reset"; Kind = "reset"; Title = "Back to the recommendation"; ApplyText = "Reset them"
                Message = "Your own values replace the recommendation for $(@(Get-CustomSwitchRows $s).Count) game setting(s). Put every one back to what is recommended for this PC (the profile and this PC's own recommendations)?"
                Details = $names; Data = $null })
    }
    $profileId = Get-RecommendedProfile $ref $facts ([string]$s.Preset)
    if ($profileId -ne "" -and $profileId -cne [string]$s.Preset) {
        $label = (Get-ReferenceProfile $ref $profileId).Label
        $out.Add([pscustomobject]@{ Id = "profile:$profileId"; Kind = "profile"; Title = "Recommended Profile"; ApplyText = "Use it"
                Message = "This PC ($($facts.Gpu), $($facts.VramGb) GB VRAM) best matches the '$label' profile (Series X for 16 GB+ VRAM, otherwise Series S). You are currently using '$(Get-PresetLabel ([string]$s.Preset))'.`r`n`r`nSwitching resets custom game settings to this profile's defaults."
                Details = ""; Data = $profileId })
    }
    if (Test-NvidiaGpu ([string]$facts.Gpu)) {
        $heap = Get-RecommendedHeapChoice $ref $facts.VramGb
        $now = Get-UiNvHeapMb $App $facts
        if ($null -ne $heap -and $now -ge 0 -and $now -lt [int]$heap.Mb) {
            $out.Add([pscustomobject]@{ Id = "heap:$($heap.Mb)"; Kind = "heap"; Title = "NVIDIA shader heap"; ApplyText = "Raise it"
                    Message = "Your NVIDIA driver shader heap is currently $(Get-NvHeapText $now), but this GPU needs $($heap.Mb) MiB to avoid out-of-memory device-removed crashes (0x887A0005).`r`n`r`nRaise it updates the driver profile automatically (Windows will ask for administrator approval once)."
                    Details = [string]$heap.Text; Data = [int]$heap.Mb })
        }
    }
    # Frame generation's settings are one question (Get-FrameGenerationQuestion): they only work together.
    $sysRecs = @(Get-SystemRecommendations (Get-CachedHardwareFacts))
    $fgQuestion = Get-FrameGenerationQuestion $App $sysRecs (Get-CachedHardwareFacts)
    try {
        Update-RuntimeSdkStatus $App
        $used = @{}
        $launchEnv = Get-GameEnvironment $s $App.Folders -NoRuntimes
        foreach ($w in @(Get-RuntimeLaunchWarnings $App.RuntimeSdks $launchEnv)) { $used[[string]$w.Item.Id] = [string]$w.Why }
        $nvidia = Test-NvidiaGpu ([string]$facts.Gpu)
        $isRtx20or30 = ([string]$facts.Gpu) -imatch 'RTX\s*[23]\d{3}'
        $slItem = @($App.RuntimeSdks.Items | Where-Object { $null -ne $_ -and [string]$_.Id -eq "streamline" }) | Select-Object -First 1
        $slMissing = $null -ne $slItem -and -not $slItem.Present
        $dlssAdded = $false
        $fetchableIds = @(Get-FetchableRuntimeIds)
        $expIds = @(Get-ExperimentalRuntimeIds)
        $seenNow = @(Get-SeenRecommendations $App)
        # A runtime sits beside its build: one skipped for one build is asked again for another.
        $build = ([string]$s.Exe).Trim().ToLowerInvariant()
        $missingRts = New-Object System.Collections.Generic.List[object]
        foreach ($item in @($App.RuntimeSdks.Items)) {
            if ($item.Present) { continue }
            $id = [string]$item.Id
            if ($fetchableIds -notcontains $id) { continue }
            $inUse = $used.ContainsKey($id)
            if (-not $inUse) {
                if ($id -eq "mfg" -or $expIds -contains $id) { continue }        # opt-in / experimental only
                if (@("dlss", "streamline", "dlss-rr", "dlss-latewarp", "dlss-int8") -contains $id -and -not $nvidia) { continue }
                if ($id -eq "dlss-int8" -and -not $isRtx20or30) { continue }     # RTX 20/30 only
            }
            if ($id -eq "streamline" -and $dlssAdded) { continue }               # fetched with DLSS
            $withSl = $id -eq "dlss" -and $slMissing -and ($nvidia -or $used.ContainsKey("streamline"))
            if ($id -eq "dlss") { $dlssAdded = $true }
            $req = $inUse -or ($withSl -and $used.ContainsKey("streamline"))
            $seenKey = "runtime:$id@$build"
            if (-not $All -and -not $req -and ($seenNow -contains $seenKey)) { continue }
            $missingRts.Add([pscustomobject]@{ Id = $id; SeenKey = $seenKey; Required = $req; WithStreamline = $withSl })
        }
        if ($missingRts.Count -gt 0) {
            $rtIds = @($missingRts | ForEach-Object { [string]$_.Id })
            $reqIds = @($missingRts | Where-Object { $_.Required } | ForEach-Object { [string]$_.Id })
            $optSeenKeys = @($missingRts | Where-Object { -not $_.Required } | ForEach-Object { [string]$_.SeenKey })
            $anyReq = $reqIds.Count -gt 0
            $bullets = New-Object System.Collections.Generic.List[string]
            foreach ($mr in $missingRts) {
                $lbl = Get-RuntimeShortLabel ([string]$mr.Id)
                $desc = Get-RuntimeShortSummary ([string]$mr.Id)
                $tag = if ($mr.Required) { " (required by your settings)" } else { "" }
                if ($desc -ne "") { $bullets.Add("- ${lbl}${tag}: $desc") }
                else { $bullets.Add("- ${lbl}${tag}") }
            }
            $intro = if ($rtIds.Count -eq 1) {
                "1 runtime is missing for this build:"
            } else {
                "$($rtIds.Count) runtimes are missing for this build:"
            }
            $paras = New-Object System.Collections.Generic.List[string]
            $paras.Add("$intro`r`n`r`n$($bullets -join "`r`n")")
            if ($anyReq) {
                $paras.Add("Runtimes marked as required are needed by your current settings and will be checked again until installed.")
            }
            $paras.Add("Download installs $(if ($rtIds.Count -eq 1) { 'it' } else { 'them' }) automatically in the background. You can keep using Rebar while the download finishes.")
            $rtTitle = if ($rtIds.Count -eq 1) { "Missing Runtime" } else { "Missing Runtimes" }
            $rtBtn = if ($rtIds.Count -eq 1) { "Download" } else { "Download All" }
            $out.Add([pscustomobject]@{
                Id = "runtimes:" + ($rtIds -join ",") + "@$build"
                Kind = "runtimes"
                Title = $rtTitle
                ApplyText = $rtBtn
                Required = $anyReq
                Message = ($paras -join "`r`n`r`n")
                Details = ""
                Data = [pscustomobject]@{ Ids = $rtIds; OptSeenKeys = $optSeenKeys; RequiredIds = $reqIds }
            })
        }
    } catch { }
    if ($null -ne $fgQuestion) { $out.Add($fgQuestion) }
    $grouped = if ($null -ne $fgQuestion -or @($sysRecs | Where-Object { [string]$_.Key -eq "REBAR_FRAME_GENERATION" }).Count -gt 0) { Get-FrameGenerationKeys } else { @() }
    foreach ($r in $sysRecs) {
        if ($grouped -contains [string]$r.Key) { continue }
        $now = Get-SwitchValue $s ([string]$r.Key)
        if (Test-SystemRecommendationMet $r $now) { continue }
        $nowText = if ($now -ne "") { $now } else { "unset (the default)" }
        $out.Add([pscustomobject]@{ Id = "switch:$($r.Key)=$($r.Value)"; Kind = "switch"; Title = (Format-SwitchLabel ([string]$r.Key)); ApplyText = "Apply"
                Message = "$($r.Why)`r`n`r`nRecommended for this PC: $($r.Key)=$($r.Value)$(if ($r.AtLeast) { ' or more' }). Yours now: $nowText."
                Details = ""; Data = $r })
    }
    $out.ToArray()
}

function Get-FrameGenerationKeys { @("REBAR_UPSCALER", "REBAR_FRAME_GENERATOR", "REBAR_FRAME_GENERATION", "REBAR_FG_BACKEND", "REBAR_SL_BUFFERS") }

function Get-RuntimeQuestionText([string]$Id, [string]$Label, [bool]$WithStreamline, [bool]$StreamlineInUse) {
    # The start-up question for a missing runtime, in plain words: Title, Body (what it is and what
    # is lost without it), What (what Fetch it downloads). DLSS with a missing Streamline is one
    # question: get-runtimes.ps1 fetches Streamline with DLSS.
    $slLoss = if ($StreamlineInUse) { "Without Streamline, frame generation will not work on the Streamline backend recommended for this PC: the game shows only the frames it renders." } else { "Without Streamline, only the Streamline frame generation backend is lost; the layer's own path works without it." }
    switch ($Id) {
        "dlss" {
            if ($WithStreamline) {
                return [pscustomobject]@{ Title = "NVIDIA DLSS and Streamline are missing"; What = "DLSS and Streamline together"
                    Body = "DLSS and Streamline were not found for this build.`r`n`r`nWithout DLSS there is no DLSS upscaling (the game's own upscaler runs instead) and no DLSS frame generation. $slLoss" }
            }
            return [pscustomobject]@{ Title = "NVIDIA DLSS is missing"; What = "DLSS"
                Body = "DLSS was not found for this build.`r`n`r`nWithout it there is no DLSS upscaling (the game's own upscaler runs instead) and no DLSS frame generation, on either backend." }
        }
        "streamline" {
            return [pscustomobject]@{ Title = "Streamline is missing"; What = "Streamline"
                Body = "Streamline was not found for this build. It runs DLSS frame generation and spaces the generated frames out evenly.`r`n`r`n$slLoss" }
        }
        "fsr" {
            return [pscustomobject]@{ Title = "AMD FSR is missing"; What = "FSR"
                Body = "FSR was not found for this build.`r`n`r`nWithout it there is no FSR upscaling and no FSR frame generation." }
        }
        "d3d12" {
            return [pscustomobject]@{ Title = "D3D12 Agility SDK is missing"; What = "the Agility SDK"
                Body = "This build needs Microsoft's D3D12 Agility SDK, and it was not found.`r`n`r`nWithout it the game falls back to the D3D12 runtime that comes with Windows, which can lack features the layer uses: the picture can be wrong, or the game can crash." }
        }
        "shader-replace" {
            return [pscustomobject]@{ Title = "Replacement shaders are missing"; What = "the replacement shaders"
                Body = "Replacement shaders were not found for this build.`r`n`r`nWithout them every shader runs as translated, and ray traced shadows and reflections are missing." }
        }
        "mfg" {
            return [pscustomobject]@{ Title = "MFG unlocker is missing"; What = "the MFG unlocker"
                Body = "MFG Unlocker is on, but it was not found.`r`n`r`nWithout it, frame generation above 2x is not unlocked." }
        }
    }
    [pscustomobject]@{ Title = "$Label is missing"; What = $Label; Body = "$Label was not found for this build." }
}

function Get-FrameGenerationQuestion($App, $SysRecs, $Facts) {
    # This PC's frame generation settings as one start-up question, when any differs: what changes,
    # why each matters, what happens without them, and whether Streamline (which they use) is there.
    # Kind "switches", Data the rows; $null when there is nothing to change or no frame generation
    # is recommended (no RTX 40 or 50 card).
    $keys = Get-FrameGenerationKeys
    $rows = @($SysRecs | Where-Object { $keys -contains [string]$_.Key })
    if (@($rows | Where-Object { [string]$_.Key -eq "REBAR_FRAME_GENERATION" }).Count -eq 0) { return $null }
    $s = $App.Settings
    $open = @($rows | Where-Object { -not (Test-SystemRecommendationMet $_ (Get-SwitchValue $s ([string]$_.Key))) })
    if ($open.Count -eq 0) { return $null }
    $names = @{ REBAR_UPSCALER = "Upscaler"; REBAR_FRAME_GENERATOR = "Frame generator"; REBAR_FRAME_GENERATION = "Frame generation"; REBAR_FG_BACKEND = "Frame generation backend"; REBAR_SL_BUFFERS = "Streamline buffers" }
    $defaults = @{ REBAR_UPSCALER = "unset (the game's own)"; REBAR_FRAME_GENERATOR = "unset"; REBAR_FRAME_GENERATION = "off"; REBAR_FG_BACKEND = "unset (the layer's own path)"; REBAR_SL_BUFFERS = "unset (4)" }
    $card = ([regex]::Match([string]$Facts.Gpu, 'RTX\s*\d{4}')).Value
    if ($card -eq "") { $card = "card" }
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($r in $open) {
        $k = [string]$r.Key
        $now = Get-SwitchValue $s $k
        $nowText = if ($now -ne "") { $now } else { [string]$defaults[$k] }
        $lines.Add("- $($names[$k]) ($k): $nowText -> $($r.Value)$(if ($r.AtLeast) { ' or more' })`r`n  $($r.Why)")
    }
    $msg = "Your $card can run DLSS frame generation, but these settings keep it from working as it should:`r`n`r`n$($lines -join "`r`n`r`n")"
    $msg += "`r`n`r`nWithout them, expect uneven frame pacing (stutter and judder, worst when the camera turns fast), generated frames that never reach the screen, and visual artifacts such as ghosting and smearing around moving objects."
    $usesSl = @($rows | Where-Object { [string]$_.Key -eq "REBAR_FRAME_GENERATOR" -and [string]$_.Value -eq "dlss" }).Count -gt 0
    $slItem = @($App.RuntimeSdks.Items | Where-Object { $null -ne $_ -and [string]$_.Id -eq "streamline" }) | Select-Object -First 1
    if ($usesSl -and $null -ne $slItem -and -not $slItem.Present) {
        $msg += "`r`n`r`nThese settings use Streamline, which is not downloaded yet (or its download is still running). Frame generation will not work until it is there: Build & Tools > Runtimes > Fetch missing gets it."
    }
    $msg += "`r`n`r`nApply changes them all. You can change them back under Game Settings > Frame gen."
    $id = "switches:frame-generation:" + (@($rows | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ";")
    [pscustomobject]@{ Id = $id; Kind = "switches"; Title = "Recommended frame generation settings"; ApplyText = "Apply"
        Message = $msg; Details = ""; Data = $rows }
}

function Test-RecommendationOpen($App, $Rec) {
    # Still worth asking after the ones before it were applied (a reset or a profile settles switches).
    switch ([string]$Rec.Kind) {
        "switch" { return -not (Test-SystemRecommendationMet $Rec.Data (Get-SwitchValue $App.Settings ([string]$Rec.Data.Key))) }
        "switches" { return @(@($Rec.Data) | Where-Object { -not (Test-SystemRecommendationMet $_ (Get-SwitchValue $App.Settings ([string]$_.Key))) }).Count -gt 0 }
        "profile" { return [string]$App.Settings.Preset -cne [string]$Rec.Data }
        "reset" { return @(Get-CustomSwitchRows $App.Settings).Count -gt 0 }
        default { return $true }
    }
}

function Invoke-UiRecommendationQueue($App, [switch]$All) {
    # The recommendations one dialog each, back to back, as the before-launch warnings are. Apply
    # (the primary button) does it; Skip leaves it; either way it is not asked again, so changing a
    # setting to one's own liking is never asked about twice. A fetched runtime or a raised heap is
    # not marked: one still missing or too small at the next start (a fetch that did not finish, a
    # build moved to a new folder) is asked again. Ask later stops here and asks the rest
    # next time. A recommendation that changes (other hardware, a new launcher) is a new one and is
    # asked. -All: everything still open, answered before or not (the Use recommended buttons).
    # Returns how many were applied.
    $seen = @(Get-SeenRecommendations $App)
    $isRequired = { param($r) $null -ne $r.PSObject.Properties["Required"] -and [bool]$r.Required }
    $list = @(Get-UiRecommendations $App -All:$All | Where-Object { $All -or (& $isRequired $_) -or $seen -notcontains [string]$_.Id })
    $fetch = New-Object System.Collections.Generic.List[string]
    $applied = 0; $asked = 0; $changed = $false; $fetchStarted = $false
    for ($k = 0; $k -lt $list.Count; $k++) {
        $r = $list[$k]
        if (-not (Test-RecommendationOpen $App $r)) { continue }
        $left = @($list | Select-Object -Skip ($k + 1) | Where-Object { Test-RecommendationOpen $App $_ }).Count
        $asked++
        $n = $asked + $left
        $title = if ($n -gt 1) { "$($r.Title) ($asked of $n)" } else { [string]$r.Title }
        $answer = Show-RebarDialog -Title $title -Kind "question" -Buttons @([string]$r.ApplyText, "Skip", "Ask later") `
            -Message ([string]$r.Message + "`r`n`r`nSkip keeps it as it is and does not ask again; Ask later stops here until the next start.") -Details ([string]$r.Details)
        if ($answer -ne [string]$r.ApplyText -and $answer -ne "Skip") { Set-Status $App "Recommendations: the rest are asked next time." "info"; break }
        if ([string]$r.Kind -eq "runtimes") {
            if ($answer -eq "Skip") {
                foreach ($sk in @($r.Data.OptSeenKeys)) { Add-SeenRecommendation $App ([string]$sk); $changed = $true }
                continue
            }
        } else {
            $redo = ($answer -eq [string]$r.ApplyText -and @("runtime", "heap") -contains [string]$r.Kind) -or (& $isRequired $r)
            if (-not $redo) { Add-SeenRecommendation $App ([string]$r.Id); $changed = $true }
            if ($answer -ne [string]$r.ApplyText) { continue }
        }
        $applied++
        try {
            switch ([string]$r.Kind) {
                "reset" { foreach ($c in @(Get-CustomSwitchRows $App.Settings)) { Set-SwitchValue $App.Settings ([string]$c.Name) "" } }
                "profile" { Set-SettingsPreset $App.Settings ([string]$r.Data) }
                "heap" { [void](Set-UiNvShaderHeap $App ([int]$r.Data)) }
                "runtime" { $fetch.Add([string]$r.Data) }
                "runtimes" {
                    Start-RuntimeFetch $App @($r.Data.Ids)
                    $fetchStarted = $true
                }
                "switch" { Set-SwitchValue $App.Settings ([string]$r.Data.Key) ([string]$r.Data.Value) }
                "switches" {
                    foreach ($row in @($r.Data)) {
                        if (-not (Test-SystemRecommendationMet $row (Get-SwitchValue $App.Settings ([string]$row.Key)))) { Set-SwitchValue $App.Settings ([string]$row.Key) ([string]$row.Value) }
                    }
                }
            }
        } catch { Set-Status $App "Could not apply '$($r.Title)': $($_.Exception.Message)" "bad" }
        # The download starts once the last runtime question is answered, not at the end of the queue.
        if ($fetch.Count -gt 0 -and @($list | Select-Object -Skip ($k + 1) | Where-Object { [string]$_.Kind -eq "runtime" -and (Test-RecommendationOpen $App $_) }).Count -eq 0) {
            Start-RuntimeFetch $App $fetch.ToArray(); $fetch.Clear(); $fetchStarted = $true
        }
    }
    if ($fetch.Count -gt 0) { Start-RuntimeFetch $App $fetch.ToArray() }
    if ($applied -gt 0) {
        Set-PlayView $App
        Set-SwitchGrid $App
        Update-PlayDerived $App
        if ($App.GameF1Built) { try { Load-GameSettingsIntoUi $App } catch { } }
        if ([string]$App.GameF1Page -eq (Get-ShaderHeapPageKey)) { try { Update-ShaderHeapPanel $App } catch { } }
        if (-not $fetchStarted) { Set-Status $App "Applied $applied recommendation(s)." "ok" }
    } elseif ($All -and $asked -eq 0) {
        Set-Status $App "Nothing to recommend: this PC already has the recommended settings." "ok"
    }
    if ($changed -or $applied -gt 0) { Save-AppSettings $App }
    $applied
}

function Show-RecommendedSettings($App) {
    # At start: the recommendations not asked before (Invoke-UiRecommendationQueue), once a run.
    $App.RecommendationsShown = $true
    [void](Invoke-UiRecommendationQueue $App)
}

function Invoke-UiD3d12Click($App, $Control, $Info) {
    Update-D3d12Status $App -Force
    if ($null -ne $App.D3d12 -and -not $App.D3d12.Enabled) {
        Show-D3d12InstallNotice $App
    } else {
        Set-Status $App "Direct3D 12 is enabled." "ok"
    }
}

function Test-SelectedBuildShadersWarm($App) {
    if ($null -eq $App) { return $false }
    $exe = [string]$App.Settings.Exe
    if ($exe -eq "" -or -not [IO.File]::Exists($exe)) { return $false }
    $sha = Get-CachedSha256 $exe $App.HashCache
    if ($sha -eq "") { return $false }
    $marker = Read-PreloadMarker (Get-PreloadMarkerPath $App.Folders)
    [bool](Get-PreloadDone $marker $sha).Done
}

function Update-ShaderStatus($App) {
    $e = $App.El
    if (-not $e.ContainsKey("ShaderDot") -or -not $e.ContainsKey("ShaderText")) { return }
    if (Test-SelectedBuildShadersWarm $App) {
        $e.ShaderDot.Fill = Get-UiBrush $App "Ok"
        $e.ShaderText.Text = "Preload: done"
        if ($e.ContainsKey("ShaderStatus")) { $e.ShaderStatus.ToolTip = "The pipeline preload has been run for this build. Click to open Build & Tools." }
    } else {
        $e.ShaderDot.Fill = Get-UiBrush $App "Orange"
        $e.ShaderText.Text = "Preload: not done"
        if ($e.ContainsKey("ShaderStatus")) { $e.ShaderStatus.ToolTip = "The pipeline preload has not been run for this build yet (it shortens the first menu hold). Click to open Build & Tools." }
    }
}

function Invoke-UiShaderStatusClick($App, $Control, $Info) {
    Show-Page $App "Tools"
}

function Test-ShouldShowMetricsPrompt($App) {
    # Never: Rebar does not ask for metrics, diagnostics, or reporting opt-in.
    $false
}

function Get-FoldersSaveButton($App) {
    if ($App.El.ContainsKey("FoldersSave")) { return $App.El.FoldersSave }
    if ($App.El.ContainsKey("SaveFolders")) { return $App.El.SaveFolders }
    $null
}

function Set-SaveButtonState($App, $Button, [string]$State) {
    # Sets a SaveButton to idle (gray), ok (green), or error (red) using Theme.xaml brushes.
    if ($null -eq $Button -or $null -eq $App -or $null -eq $App.Root) { return }
    $keys = switch ($State) {
        "ok"    { @("SaveOkBg", "SaveOkBorder", "SaveOkFg") }
        "error" { @("SaveErrBg", "SaveErrBorder", "SaveErrFg") }
        default { @("SaveIdleBg", "SaveIdleBorder", "SaveIdleFg") }
    }
    $bg = $App.Root.TryFindResource($keys[0])
    $bd = $App.Root.TryFindResource($keys[1])
    $fg = $App.Root.TryFindResource($keys[2])
    if ($null -ne $bg) { $Button.Background = $bg }
    if ($null -ne $bd) { $Button.BorderBrush = $bd }
    if ($null -ne $fg) { $Button.Foreground = $fg }
    $Button.Tag = $State
}

function Show-MetricsPrompt($App) {
    # No-op: metrics/diagnostics opt-in overlay is removed.
    if ($null -ne $App -and $null -ne $App.El -and $App.El.ContainsKey("MetricsPromptHost")) {
        $App.El.MetricsPromptHost.Visibility = "Collapsed"
    }
}

function Complete-MetricsPrompt($App, [bool]$OptLogs, [bool]$OptShots) {
    # Kept for tests / old handlers: never turns logging on from a prompt; just marks prompted.
    if ($null -eq $App -or $null -eq $App.Settings) { return }
    $App.Settings.MetricsPrompted = $true
    if ($App.El.ContainsKey("MetricsPromptHost")) { $App.El.MetricsPromptHost.Visibility = "Collapsed" }
    Save-AppSettings $App
    Update-ReadyState $App
    if (-not $App.Headless -and (Test-ShouldShowD3d12Notice $App)) { Show-D3d12InstallNotice $App }
    if (-not $App.Headless -and (Test-ShouldShowRuntimeSdkNotice $App)) { Show-RuntimeSdkNotice $App }
}

function Invoke-UiMetricsPromptSave($App, $Control, $Info) { Complete-MetricsPrompt $App $false $false }
function Invoke-UiMetricsPromptSkip($App, $Control, $Info) { Complete-MetricsPrompt $App $false $false }

function Save-AppSettings($App) {
    try {
        [void][IO.Directory]::CreateDirectory([string]$App.Folders.Root)
        Save-RebarSettings $App.Settings (Get-RebarPaths $App.Folders).SettingsPath
    } catch {
        Set-Status $App "Could not save the settings: $($_.Exception.Message)" "bad"
    }
}

function Open-UiFolder($App, [string]$Path, [switch]$Create, [string]$What = "folder") {
    if ($Path -eq "") { [void](Show-RebarDialog -Title "No $What set" -Message "Set the $What in Settings, Folders first." -Kind "info"); return }
    if ($App.Headless) { $App.Opened.Add($Path); return }
    try { Open-Folder -Path $Path -Create:$Create }
    catch [System.Management.Automation.RuntimeException] {
        [void](Show-RebarDialog -Title "Cannot open the $What" -Message $_.Exception.Message -Kind "warn")
    }
}

function Open-UiTextFile($App, [string]$Path) {
    if (-not [IO.File]::Exists($Path)) { [void](Show-RebarDialog -Title "No log" -Message "There is no $Path." -Kind "info"); return }
    if ($App.Headless) { $App.Opened.Add($Path); return }
    Start-Process -FilePath "notepad.exe" -WindowStyle Normal -ArgumentList ('"' + $Path + '"')
}

# ---------------------------------------------------------------- background jobs

function Get-RebarLibFunctions([string]$AppRoot) {
    # Every function the lib files define (except this UI file), for background runspaces.
    $lib = [IO.Path]::Combine($AppRoot, "lib") + "\"
    @(Get-ChildItem -Path function: | Where-Object {
            $file = $_.ScriptBlock.File
            $null -ne $file -and $file.StartsWith($lib, [StringComparison]::OrdinalIgnoreCase) -and [IO.Path]::GetFileName($file) -ne "Ui.ps1"
        })
}

function Get-RebarJobSessionState([string]$AppRoot) {
    # Serializing every lib function is slow. Do it once, then each job reuses that session state.
    if (-not (Get-Variable -Name RebarJobSessionState -Scope Script -ErrorAction SilentlyContinue)) {
        $script:RebarJobSessionState = $null
        $script:RebarJobSessionRoot = ""
    }
    if ($null -ne $script:RebarJobSessionState -and [string]$script:RebarJobSessionRoot -eq $AppRoot) {
        return $script:RebarJobSessionState
    }
    $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    foreach ($fn in Get-RebarLibFunctions $AppRoot) {
        $iss.Commands.Add((New-Object System.Management.Automation.Runspaces.SessionStateFunctionEntry $fn.Name, $fn.ScriptBlock.ToString()))
    }
    $script:RebarJobSessionState = $iss
    $script:RebarJobSessionRoot = $AppRoot
    $iss
}

function Start-UiJob($App, [string]$Name, [string]$Script, [object[]]$Arguments, [string]$OnDone) {
    # Runs $Script (text with a param block) in its own runspace with the lib functions loaded.
    # Update-UiJobs calls $OnDone ($App, $Output, $ErrorText) on the UI thread when it ends.
    $iss = Get-RebarJobSessionState ([string]$App.AppRoot)
    $runspace = [runspacefactory]::CreateRunspace($iss)
    $runspace.Open()
    $ps = [powershell]::Create()
    $ps.Runspace = $runspace
    [void]$ps.AddScript('$ErrorActionPreference = "Stop"; Set-StrictMode -Version Latest').AddStatement()
    [void]$ps.AddScript($Script)
    foreach ($a in @($Arguments)) { [void]$ps.AddArgument($a) }
    $job = @{ Name = $Name; Shell = $ps; Runspace = $runspace; Handle = $ps.BeginInvoke(); OnDone = $OnDone }
    $App.Jobs.Add($job)
    $job
}

function Update-UiJobs($App) {
    foreach ($job in $App.Jobs.ToArray()) {
        if (-not $job.Handle.IsCompleted) { continue }
        [void]$App.Jobs.Remove($job)
        $output = $null; $errorText = ""
        try {
            $output = @($job.Shell.EndInvoke($job.Handle))
            if ($job.Shell.Streams.Error.Count -gt 0) { $errorText = $job.Shell.Streams.Error[0].Exception.Message }
        } catch {
            $inner = $_.Exception
            while ($null -ne $inner.InnerException) { $inner = $inner.InnerException }
            $errorText = $inner.Message
        } finally {
            $job.Shell.Dispose(); $job.Runspace.Dispose()
        }
        $last = $null
        if ($null -ne $output -and $output.Count -gt 0) { $last = $output[$output.Count - 1] }
        & $job.OnDone $App $last $errorText
    }
}

function Stop-UiJobs($App) {
    # On close: stop and free whatever still runs.
    foreach ($job in $App.Jobs.ToArray()) {
        try { $job.Shell.Stop() } finally { $job.Shell.Dispose(); $job.Runspace.Dispose() }
    }
    $App.Jobs.Clear()
    if ($null -ne $App.HashJob) { Stop-FileHashJob $App.HashJob 0; $App.HashJob = $null }
    if ($null -ne $App.CheckJob) { [void](Stop-GameCheckJob $App.CheckJob 0); $App.CheckJob = $null }
    if ($null -ne $App.Warmup) { Stop-WarmupSession $App.Warmup; $App.Warmup = $null; $App.LaunchAfterWarmup = $false; $App.PreloadRunning = $false }
}

# ---------------------------------------------------------------- the window

function Set-RebarWindowBranding($Window, [string]$AppRoot) {
    # The Rebar name and logo on a window: Title "Rebar" and ui\Rebar.ico (16..256 px, cut from the
    # Rebar wordmark by scripts\make-icon.py) as the window icon, which is what the title bar's
    # system menu, the taskbar button and Alt-Tab show. Returns $true when the icon was set.
    $Window.Title = "Rebar"
    $ico = [IO.Path]::Combine($AppRoot, "ui\Rebar.ico")
    if (-not [IO.File]::Exists($ico)) { return $false }
    try {
        $uri = New-Object System.Uri $ico, ([System.UriKind]::Absolute)
        $Window.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create($uri, [System.Windows.Media.Imaging.BitmapCreateOptions]::None, [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
        return $true
    } catch { return $false }
}

function Set-RebarHostBranding([string]$AppRoot) {
    # The PowerShell host process: its own taskbar identity (so the window does not group under
    # PowerShell) and, when a console window exists (Rebar.ps1 run from a terminal), the title
    # "Rebar" and the Rebar icon on it. Never fatal.
    try { $Host.UI.RawUI.WindowTitle = "Rebar" } catch { }
    try {
        if (-not ("RebarShellBranding" -as [type])) {
            Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class RebarShellBranding {
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] static extern int SetCurrentProcessExplicitAppUserModelID(string id);
    [DllImport("kernel32.dll")] static extern IntPtr GetConsoleWindow();
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr LoadImage(IntPtr instance, string name, uint type, int cx, int cy, uint flags);
    [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr wparam, IntPtr lparam);
    public static void Apply(string icoPath) {
        try { SetCurrentProcessExplicitAppUserModelID("Rebar.Launcher"); } catch { }
        IntPtr console = GetConsoleWindow();
        if (console == IntPtr.Zero || icoPath == null) return;
        // IMAGE_ICON = 1, LR_LOADFROMFILE = 0x10; WM_SETICON = 0x80 (ICON_SMALL = 0, ICON_BIG = 1).
        IntPtr big = LoadImage(IntPtr.Zero, icoPath, 1, 32, 32, 0x10);
        IntPtr small = LoadImage(IntPtr.Zero, icoPath, 1, 16, 16, 0x10);
        if (big != IntPtr.Zero) SendMessage(console, 0x80, (IntPtr)1, big);
        if (small != IntPtr.Zero) SendMessage(console, 0x80, (IntPtr)0, small);
    }
}
"@
        }
        $ico = [IO.Path]::Combine($AppRoot, "ui\Rebar.ico")
        [RebarShellBranding]::Apply($(if ([IO.File]::Exists($ico)) { $ico } else { $null }))
    } catch { }
}
function New-RebarWindow {
    # Builds the window and its state without showing it. -Headless: no dialog is shown, no folder
    # or editor opened, no timer started, and every animation is off (tests and -Shots).
    # -FoldersPath, -KnownGoodPath and -BundleDir point the launcher elsewhere for tests.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$AppRoot,
        [string]$FoldersPath = "",
        [string]$LegacyFoldersPath = "",
        [string]$KnownGoodPath = "",
        [string]$BundleDir = "",
        [scriptblock]$D3d12Probe = $null,
        [switch]$Headless
    )
    Add-RebarAssemblies
    if ($FoldersPath -eq "") {
        # Embedded extract tree is wiped on every rebar.exe rebuild - keep folders in rebar home.
        $FoldersPath = Get-DefaultFoldersConfigPath $AppRoot
    }
    if ($LegacyFoldersPath -eq "") {
        foreach ($cand in @(
                [IO.Path]::Combine($AppRoot, "rebar-folders.json"),
                [IO.Path]::Combine($AppRoot, "launcher-folders.json"),
                [IO.Path]::Combine((Get-RebarHomeDir), "launcher-folders.json")
            )) {
            if (-not [string]::Equals($cand, $FoldersPath, [StringComparison]::OrdinalIgnoreCase) -and [IO.File]::Exists($cand)) {
                $LegacyFoldersPath = $cand
                break
            }
        }
        if ($LegacyFoldersPath -eq "") {
            $LegacyFoldersPath = [IO.Path]::Combine($AppRoot, "launcher-folders.json")
        }
    }
    if ($KnownGoodPath -eq "") { $KnownGoodPath = Get-KnownGoodPath $AppRoot }
    if ($BundleDir -eq "") { $BundleDir = [Environment]::GetFolderPath("Desktop") }
    $uiDir = [IO.Path]::Combine($AppRoot, "ui")
    $themePath = [IO.Path]::Combine($uiDir, "Theme.xaml")
    $animate = (Test-UiAnimations) -and -not $Headless

    $app = @{
        AppRoot = $AppRoot; ThemePath = $themePath; Headless = [bool]$Headless; Animate = $animate
        FoldersPath = $FoldersPath; KnownGoodPath = $KnownGoodPath; BundleDir = $BundleDir
        Window = $null; Root = $null; El = @{}
        Folders = $null; Settings = $null; Notes = (New-Object System.Collections.Generic.List[string])
        Builds = @(); Containment = $null; HeldLocks = @(); LockKey = $null; HashCache = [hashtable]::Synchronized(@{}); HashJob = $null; HashPending = $false
        Reference = $null; ReferenceError = ""; ReferenceDoc = $null; CheckCache = $null; CheckJob = $null; CheckResult = $null; CheckError = ""; PendingLaunch = $false
        D3d12 = $null; D3d12Notified = $false; D3d12Probe = $(if ($null -ne $D3d12Probe) { $D3d12Probe } else { { Test-Direct3D12 } })
        RuntimeSdks = $null; RuntimeSdksNotified = $false; RuntimeFetch = $null; OptiScalerBusy = $false; OptiScalerMfgBusy = $false; OptiScalerNvidiaBusy = $false; RuntimeFetchIds = @(); RuntimeFetchCommand = ""; RuntimeFetchNames = ""; RuntimeFetchLog = ""
        Run = $null; Memory = $null; Preload = $null; PreloadRunning = $false; PreloadTick = 0; Warmup = $null; LaunchAfterWarmup = $false; Compile = $null; Prereqs = $null
        Elevated = $null; ContainmentLog = ""; ContainmentCommand = ""; Jobs = (New-Object System.Collections.Generic.List[object])
        Loading = $false; FolderBoxPaths = @{}; Page = ""; PageBusy = $false; PageBusySince = $null; PagePending = ""; PageDataPending = ""; PageNavSync = $false
        PageLoadName = ""; PageLoadSteps = @(); PageLoadIndex = 0; PageLoadBusy = $false; PageLoadScheduled = $false; PageLoadState = @{}; PageLoadTimer = $null
        PhotosLoading = $false; ModsPageSyncing = $false; ModsSyncAgain = $false; RelNotesFill = $null; AmbientStarted = $false; AmbientPrepared = $false; AmbientHeld = $null; HeldAnimations = $null; PlayBackgroundSet = $false; BootSlice = 0
        ShowingError = $false; SwitchTable = $null
        DialogQueue = (New-Object System.Collections.Generic.List[object]); DialogBusy = $false
        BootStatusPending = $false; StartupUiPending = $false
        SaveKeys = @((Get-SaveChoices).Keys)
        PlayerLabels = @("Player 1 (the saves so far)", "Player 2", "Player 3", "Player 4"); OfferLegacyRoot = ""
        DialogAnswers = (New-Object System.Collections.Generic.Queue[string]); DialogLog = (New-Object System.Collections.Generic.List[object])
        Opened = (New-Object System.Collections.Generic.List[string]); Errors = (New-Object System.Collections.Generic.List[string])
        StatusLog = (New-Object System.Collections.Generic.List[string])
        RunTimer = $null; PollTimer = $null; Ready = $false
        Intro = $null; IntroHeld = $false; IntroTimer = $null; IntroHideTimer = $null; IntroHandlersWired = $false
        IntroTickBusy = $false
        IntroMusic = $null; IntroMusicSession = $false; IntroMusicStarted = $null
        IntroMusicKind = $null; IntroMusicPath = ""; IntroMusicRetry = $null; IntroMusicRetryN = 0
        IntroMusicPaused = $false; IntroMusicVolume = 0.9; IntroMusicVolumeUi = $false; IntroVolumeSaveTimer = $null
        BrandHeld = $false
        GameF1Page = "display"; GameF1Topic = ""; GameF1TopicPage = ""; GameF1Controls = @{}; GameF1Built = $false; GameF1RowCount = 0; GameF1RowsByPage = @{}; GameF1PagesBuilt = @{}; ShaderHeapView = $null; IniValues = @{}
        VramTrimUndo = $null; ProfilesStore = $null
        DefaultsReset = $false
        HostExe = ""
        SettingsPath = ""
        UpdateInfo = $null; UpdateCheckRunning = $false; UpdateCheckQuiet = $false; UpdateInstallRunning = $false; UpdateOfferShown = $false; UpdateOfferPending = $false; PcSetupChecks = @(); PcSetupSaveSources = @(); PcSetupLoading = $false; PcSetupLoaded = $false; PcSetupSourcesLoading = $false; PcSetupSourcesLoaded = $false
        # Sub-tabs & catalog/async state (initialized up front for StrictMode safety)
        ModsSubTab = "Installed"; SavesSubTab = "Backups"
        PortwatchModsCatalog = $null; Gta6ModsCatalog = @(); UnifiedModsCatalog = $null
        ModsCatalogLoading = $false; ModsCatalogLoaded = $false; ModsCatalogFresh = $false
        ModsCatalogSource = "all"; ModsCatalogCategory = "all"; ModsCatalogLimit = 80; ModsCatalogInstalling = @{}
        ModsIniMode = "visual"; ModsIniCurrentPath = ""; ModsIniOriginalText = ""; ModsIniControls = @()
        ModsUpdateMap = @{}; ModsUpdateChecking = $false; ModsUpdateChecked = $false; ModsUpdateTargets = @(); ModsUpdateSawCatalog = $false
        ModsUpdateInstalling = $false; ModsUpdateInstallCount = 0; ModsUpdateCheckAgain = $false; ModsUpdateResult = ""; ModsPrereqUpdating = ""
        ModsUpdateQueue = @(); ModsUpdateCurrent = $null; ModsUpdateDone = @(); ModsUpdateFailed = @()
        ModsPageSnapshot = $null; ModsPageLoading = $false; ModsPageLoadAgain = $false; ModsPageSnapshotStale = $false; ModsPageApply = $false
        ModsPageDataEpoch = 0; ModsPageLoadEpoch = 0
        ModsOpenConfigKey = ""; ModsCardIniPath = ""; ModsCardIniMode = "visual"; ModsCardIniOriginal = ""; ModsCardIniRawText = ""
        ModsCardIniControls = @(); ModsCardIniStructure = $null; ModsCardIniBox = $null
        DownloadsWatch = $null
        PortwatchReport = $null; PortwatchLoading = $false
        RemoteReleases = $null; ReleaseNotesLoading = $false; RelFilterKind = "All"
        CuratedSaves = @(); CuratedSavesLoading = $false; CuratedSavesLoaded = $false
        StorageScanLoading = $false; LastStorageSummary = ""
        NavLabels = @{}; FrameGenAddons = $null; LastBundle = ""; MinimizedForRun = $false
        RecommendationsShown = $false; ToolByLabel = @{}; CheckShown = $false
        CreditIndex = 0; CreditNext = $null; CreditTimer = $null; Credits = @()
        IntroVisual = $null; PageFadeOut = $null; PageFadeToken = ""
        Monitors = @(); PhotoItems = @(); BenchRunA = $null; BenchRunB = $null
    }
    $script:RebarApp = $app

    $main = ConvertFrom-RebarXaml -Path ([IO.Path]::Combine($uiDir, "Main.xaml")) -ThemePath $themePath -Animate $animate
    $app.Window = $main.Root
    [void](Set-RebarWindowBranding $app.Window $AppRoot)
    $app.El = $main.Names
    $app.Root = $main.Names.Root
    Initialize-BrandMark $app

    # folders, then the settings that live in the work folder
    $read = Read-RebarFolders $FoldersPath $LegacyFoldersPath
    $app.Folders = $read.Folders
    foreach ($n in $read.Notes) { $app.Notes.Add($n) }
    # Copy a one-time migrate out of the extract tree into durable home before the next wipe.
    if ($read.Source -eq "legacy" -and -not [IO.File]::Exists($FoldersPath)) {
        try { Save-RebarFolders $app.Folders $FoldersPath } catch { $app.Notes.Add("Could not migrate folders to $FoldersPath ($($_.Exception.Message)).") }
    }
    Import-AppSettings $app
    # The rebar.exe that started this launcher (-RebarExe / REBAR_LAUNCHER_EXE) is always the build,
    # no Browse required. Without it, a saved exe that is still there stays; else the rebar.exe found
    # beside the launcher or in its parent folders (or <Rebar folder>\bin\rebar.exe).
    $hostExe = Resolve-RebarExe $AppRoot
    $app.HostExe = $hostExe
    if ($hostExe -ne "" -and ([string]$env:REBAR_LAUNCHER_EXE -ne "" -or -not [IO.File]::Exists([string]$app.Settings.Exe))) {
        $app.Settings.Exe = $hostExe
    }
    # Game beside rebar.exe, or REBAR_GAME_DIR from the host, when no folder is set yet.
    $gameOk = [string]$app.Folders.GameDir -ne "" -and [IO.File]::Exists((Get-RebarPaths $app.Folders).GameExe)
    if (-not $gameOk) {
        $hint = $null
        if (-not [string]::IsNullOrWhiteSpace($env:REBAR_GAME_DIR) -and [IO.Directory]::Exists($env:REBAR_GAME_DIR)) {
            $hint = $env:REBAR_GAME_DIR
        } elseif ($hostExe -ne "") {
            $beside = [IO.Path]::Combine([IO.Path]::GetDirectoryName($hostExe), (Get-GameExeName))
            if ([IO.File]::Exists($beside)) { $hint = [IO.Path]::GetDirectoryName($beside) }
        }
        if ($hint) { [void](Set-AppGameDir $app $hint) }
    }

    # the game check reference and cache
    try { $app.Reference = Read-KnownGood $KnownGoodPath } catch { $app.ReferenceError = $_.Exception.Message }
    $app.CheckCache = Read-GameCheckCache (Get-GameCheckCachePath $app.Folders)

    # fixed lists
    # The profiles larp itself ships (docs\launchers\*.bat), by their own titles.
    $app.El.PresetPicker.ItemsSource = @((Get-RebarPresets).Values | ForEach-Object { [string]$_.Label })
    if ($app.El.ContainsKey("PlayerPicker")) {
        $app.El.PlayerPicker.ItemsSource = @($app.PlayerLabels)
    }
    $app.El.LogLevel.ItemsSource = @(Get-LogLevels)
    $app.El.SaveChoice.ItemsSource = @((Get-SaveChoices).Values)
    if ($app.El.ContainsKey("StemTier")) { $app.El.StemTier.ItemsSource = @(Get-StemTiers); $app.El.StemTier.SelectedIndex = 0 }
    $table = New-Object System.Data.DataTable "Switches"
        [void]$table.Columns.Add("Name", [string])
    [void]$table.Columns.Add("Value", [string])
    [void]$table.Columns.Add("Label", [string])
    $app.SwitchTable = $table
    $app.El.SwitchGrid.ItemsSource = $table.DefaultView
    if ($app.El.ContainsKey("VersionText")) { $app.El.VersionText.Text = "version $(Get-RebarVersion)" }
    $app.El.StatusRight.Text = "Rebar $(Get-RebarVersion)"
    # The embedding rebar.exe already forced the build: hide Browse so users do not pick a second exe.
    if ($app.El.ContainsKey("BuildBrowse") -and -not [string]::IsNullOrWhiteSpace($env:REBAR_LAUNCHER_EXE)) {
        $app.El.BuildBrowse.Visibility = "Collapsed"
    }

    if ($Headless) { Set-PlayBackground $app }

    Connect-RebarHandlers $app
    Set-PlayView $app
    Set-SettingsView $app
    if (-not $Headless -and (Test-GtaViRichPresenceInstalled ([string]$app.Settings.Exe))) {
        try { [void](Start-GtaViRichPresenceBridge) } catch { }
    } elseif (-not $Headless -and [bool]$app.Settings.DiscordRpcEnabled -and (Test-ValidDiscordAppId ([string]$app.Settings.DiscordAppId))) {
        try { [void](Start-RebarDiscordPresence $app.Settings "In Rebar Launcher") } catch { }
    }
    Set-SwitchGrid $app
    Show-Page $app "Play"
    if ($app.El.ContainsKey("DumpShots")) { $app.El.DumpShots.IsChecked = [bool]$app.Settings.IncludeScreenshots }
    Update-LogsDirBox $app
    Set-SaveButtonState $app (Get-FoldersSaveButton $app) "idle"
    if ($app.El.ContainsKey("LogsDirSave")) { Set-SaveButtonState $app $app.El.LogsDirSave "idle" }
    if ($app.Notes.Count -gt 0) { Set-Status $app "Some saved settings were invalid; defaults used." "warn" }
    elseif ($app.DefaultsReset) { Set-Status $app "This build has new play defaults: the game settings were reset to them (the old file was kept as a .bak beside it)." "ok" }
    else { Set-Status $app "Ready." "ok" }

    $app.RunTimer = New-Object System.Windows.Threading.DispatcherTimer
    $app.RunTimer.Interval = [TimeSpan]::FromSeconds(1)
    Add-UiHandler $app.RunTimer "Tick" "Invoke-UiRunTick"
    $app.PollTimer = New-Object System.Windows.Threading.DispatcherTimer
    $app.PollTimer.Interval = [TimeSpan]::FromMilliseconds(200)
    Add-UiHandler $app.PollTimer "Tick" "Invoke-UiPollTick"
    $app.Ready = $true
    Update-SegmentPill $app "Console"
    Update-SegmentPill $app "Profile"

    # Heavy work (builds list, game check, D3D12, runtimes) after the first paint. The dusk intro
    # is the first thing on screen.
    if ($Headless) {
        Update-BuildList $app
        Set-CheckView $app
        Update-GameFilesStatus $app
        Update-ShaderStatus $app
        Update-D3d12Status $app
        Update-RuntimeSdkStatus $app
        Update-ToolsView $app
        Update-LogsView $app
        Update-Memory $app
        Update-LockState $app
        Update-ReadyState $app
        $app.BootStatusPending = $false
        $app.StartupUiPending = $false
        [void](Show-Intro $app)
    } else {
        $app.BootStatusPending = $true
        $app.StartupUiPending = $true
        if ($app.El.ContainsKey("D3d12Text")) {
            $app.El.D3d12Text.Text = "Direct3D 12: ..."
            if ($app.El.ContainsKey("D3d12Dot")) { $app.El.D3d12Dot.Fill = Get-UiBrush $app "Muted" }
        }
        if ($app.El.ContainsKey("ShaderText")) {
            $app.El.ShaderText.Text = "Preload: ..."
            if ($app.El.ContainsKey("ShaderDot")) { $app.El.ShaderDot.Fill = Get-UiBrush $app "Muted" }
        }
        Update-ReadyState $app
        # The intro is the first visible UI: cover the launcher, build the dusk scene, then show.
        $held = [bool](Enter-IntroHold $app)
        if ($held) {
            Complete-UiStartupUi $app
        }
        try {
            Restore-UiWindowPlacement $app
            $app.Window.Show()
            try { $app.Window.UpdateLayout() } catch { }
            if ($null -ne $app.Intro -and [bool]$app.Intro.Running) {
                try { Update-IntroFrame $app } catch { }
            }
            Invoke-BringWindowToFrontOnce $app.Window
        } catch { }
        if (-not $held) {
            Complete-UiStartupUi $app
        }
        # Decode the Play backdrop after the intro, so the first dusk frames stay smooth.
        if ($null -eq $app.Intro -or -not [bool]$app.Intro.Running) { Set-PlayBackground $app }
        # Leave the build list, game check and shader status to Complete-UiBootStatus so the
        # window can paint and take input as soon as Show returns.
        Update-ReadyState $app
    }
    $app
}

function Set-PlayBackground($App) {
    # Play page photograph. Decode after Show on a live start so the window is not held for it.
    if ($null -eq $App -or -not $App.El.ContainsKey("PlayBgRect")) { return }
    if ([bool]$App.PlayBackgroundSet) { return }
    $App.PlayBackgroundSet = $true
    $playBgPath = [IO.Path]::Combine([string]$App.AppRoot, "ui\play-background.jpg")
    if (-not [IO.File]::Exists($playBgPath)) { return }
    try {
        $bmp = New-Object System.Windows.Media.Imaging.BitmapImage
        $bmp.BeginInit()
        $bmp.UriSource = New-Object System.Uri $playBgPath, ([System.UriKind]::Absolute)
        $bmp.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        $bmp.EndInit()
        $bmp.Freeze()
        $bgBrush = New-Object System.Windows.Media.ImageBrush $bmp
        $bgBrush.Stretch = [System.Windows.Media.Stretch]::UniformToFill
        $bgBrush.AlignmentX = [System.Windows.Media.AlignmentX]::Center
        $bgBrush.AlignmentY = [System.Windows.Media.AlignmentY]::Top
        $bgBrush.Freeze()
        $App.El.PlayBgRect.Fill = $bgBrush
    } catch { }
}

function Import-AppSettings($App) {
    # Reads rebar-launcher-settings.json from the work folder (or the old launcher-settings.json once).
    # The game choices are the live profile (larp's .bat file) plus the saved deltas.
    $paths = Get-RebarPaths $App.Folders
    $App.SettingsPath = $paths.SettingsPath
    $s = Read-RebarSettings $paths.SettingsPath $paths.LegacySettingsPath
    $App.Settings = $s.Settings
    # The music panel starts at the volume last set on it (Request-IntroMusicVolumeSave).
    if ($App.Settings.Contains("IntroMusicVolume")) { $App.IntroMusicVolume = [double]$App.Settings.IntroMusicVolume }
    foreach ($n in $s.FellBack) { $App.Notes.Add($n) }
    # Saved by another layout of the launcher's choices: the game choices are the recommendation's
    # now (the old file was kept as .bak). Written back at once so the next start keeps them.
    $App.DefaultsReset = $false
    if ($s.Reset) {
        $App.DefaultsReset = $true
        try { Save-RebarSettings $App.Settings (Get-RebarPaths $App.Folders).SettingsPath } catch { }
    }
}
function Show-RebarWindow {
    # The entry Rebar.ps1 calls. With -Shots <dir> it renders every page to PNG files headless
    # (with this PC's own folders and settings, read only) instead of showing the window.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$AppRoot, [string]$Shots = "")
    if ($Shots -ne "") {
        $app = New-RebarWindow -AppRoot $AppRoot -Headless
        try { Save-RebarShots $app $Shots } finally { Stop-UiJobs $app }
        return
    }
    Set-RebarHostBranding $AppRoot
    $app = New-RebarWindow -AppRoot $AppRoot
    try {
        # New-RebarWindow already Show()s so the first paint is not stuck behind ShowDialog's
        # return; keep the dispatcher running until the window closes.
        if ($app.Window.IsVisible) {
            $frame = New-Object System.Windows.Threading.DispatcherFrame
            $app.WindowFrame = $frame
            $app.Window.add_Closed({
                    param($s, $e)
                    $a = Get-RebarApp
                    if ($null -ne $a -and $null -ne $a.WindowFrame) { $a.WindowFrame.Continue = $false }
                })
            [System.Windows.Threading.Dispatcher]::PushFrame($frame)
        } else {
            [void]$app.Window.ShowDialog()
        }
    } finally {
        $app.RunTimer.Stop(); $app.PollTimer.Stop()
        Stop-UiJobs $app
        # A preload still open in its console: rebar.lock goes with this window (a run's goes
        # in Complete-Run, which closing the window always reaches).
        if ($null -ne $app.Preload -and $app.Preload.LockLine -ne "") { [void](Exit-OwnLock $app.Preload.LockPath $app.Preload.LockLine) }
    }
}

function Connect-RebarHandlers($App) {
    $e = $App.El
    Add-UiHandler $App.Window.Dispatcher "UnhandledException" "Invoke-UiDispatcherError"
    Add-UiHandler $App.Window "Loaded" "Invoke-UiWindowLoaded"
    Add-UiHandler $App.Window "ContentRendered" "Invoke-UiWindowContentRendered"
    Add-UiHandler $App.Window "Activated" "Invoke-UiWindowActivated"
    Add-UiHandler $App.Window "Closing" "Invoke-UiWindowClosing"
    Add-UiHandler $App.Window "Closed" "Invoke-UiWindowClosed"
    Add-UiHandler $App.Window "StateChanged" "Invoke-UiWindowStateChanged"
    Add-UiHandler $e.BtnMin "Click" "Invoke-UiCaptionMin"
    Add-UiHandler $e.BtnMax "Click" "Invoke-UiCaptionMax"
    Add-UiHandler $e.BtnClose "Click" "Invoke-UiCaptionClose"
    if ($e.ContainsKey("D3d12Status")) { Add-UiHandler $e.D3d12Status "Click" "Invoke-UiD3d12Click" }
    if ($e.ContainsKey("ShaderStatus")) { Add-UiHandler $e.ShaderStatus "Click" "Invoke-UiShaderStatusClick" }
    if ($e.ContainsKey("WarmupCancel")) { Add-UiHandler $e.WarmupCancel "Click" "Invoke-UiWarmupCancel" }
    foreach ($nav in "NavPlay", "NavSetup", "NavSaves", "NavPhotos", "NavDlc", "NavMods", "NavPortWatch", "NavGame", "NavGameFiles", "NavTools", "NavLogs", "NavReleaseNotes", "NavSettings") {
        if ($e.ContainsKey($nav)) { Add-UiHandler $e[$nav] "Checked" "Invoke-UiNavChecked" }
    }
    if ($e.ContainsKey("PhotosRefresh")) { Add-UiHandler $e.PhotosRefresh "Click" "Update-PhotosPage" }
    if ($e.ContainsKey("PhotosList")) { Add-UiHandler $e.PhotosList "SelectionChanged" "Invoke-UiPhotoSelected" }
    if ($e.ContainsKey("PhotosExportOne")) { Add-UiHandler $e.PhotosExportOne "Click" "Invoke-UiPhotoExportOne" }
    if ($e.ContainsKey("PhotosExportAll")) { Add-UiHandler $e.PhotosExportAll "Click" "Invoke-UiPhotoExportAll" }
    if ($e.ContainsKey("PhotosDelete")) { Add-UiHandler $e.PhotosDelete "Click" "Invoke-UiPhotoDelete" }
    if ($e.ContainsKey("DiscordRpcCheck")) {
        foreach ($ev in "Checked", "Unchecked") { Add-UiHandler $e.DiscordRpcCheck $ev "Invoke-UiSocialSettingsChanged" }
    }
    if ($e.ContainsKey("DiscordAppIdBox")) { Add-UiHandler $e.DiscordAppIdBox "LostFocus" "Invoke-UiSocialSettingsChanged" }
    if ($e.ContainsKey("DiscordRichPresenceInstallBtn")) { Add-UiHandler $e.DiscordRichPresenceInstallBtn "Click" "Invoke-UiDiscordRichPresenceInstall" }
    if ($e.ContainsKey("GamepadNavCheck")) {
        foreach ($ev in "Checked", "Unchecked") { Add-UiHandler $e.GamepadNavCheck $ev "Invoke-UiSocialSettingsChanged" }
    }
    if ($e.ContainsKey("CreateDesktopShortcutBtn")) { Add-UiHandler $e.CreateDesktopShortcutBtn "Click" "Invoke-UiCreateDesktopShortcut" }
    if ($e.ContainsKey("AutoFindGameBtn")) { Add-UiHandler $e.AutoFindGameBtn "Click" "Invoke-UiAutoFindGame" }
    if ($e.ContainsKey("ScanStorageBtn")) { Add-UiHandler $e.ScanStorageBtn "Click" "Invoke-UiScanStorage" }
    if ($e.ContainsKey("CoolStartResetBtn")) { Add-UiHandler $e.CoolStartResetBtn "Click" "Invoke-UiCoolStart" }
    if ($e.ContainsKey("LogsExportSanitized")) { Add-UiHandler $e.LogsExportSanitized "Click" "Invoke-UiExportSanitizedLog" }
    foreach ($mt in "ModsTabBtnInstalled", "ModsTabBtnCatalog") {
        if ($e.ContainsKey($mt)) { Add-UiHandler $e[$mt] "Click" "Invoke-UiModsSubTab" }
    }
    if ($e.ContainsKey("ModsViseInstallBtn")) { Add-UiHandler $e.ModsViseInstallBtn "Click" "Invoke-UiModsInstallVise" }
    if ($e.ContainsKey("ModsViceHookInstallBtn")) { Add-UiHandler $e.ModsViceHookInstallBtn "Click" "Invoke-UiModsInstallViceHook" }
    if ($e.ContainsKey("ModsWatchCancel")) { Add-UiHandler $e.ModsWatchCancel "Click" "Invoke-UiModsWatchCancel" }
    if ($e.ContainsKey("ModsInstallLocal")) { Add-UiHandler $e.ModsInstallLocal "Click" "Invoke-UiModsInstallLocal" }
    if ($e.ContainsKey("ModsIniPicker")) { Add-UiHandler $e.ModsIniPicker "SelectionChanged" "Invoke-UiModsIniPicked" }
    if ($e.ContainsKey("ModsIniModeVisual")) { Add-UiHandler $e.ModsIniModeVisual "Click" "Invoke-UiModsIniMode" }
    if ($e.ContainsKey("ModsIniModeRaw")) { Add-UiHandler $e.ModsIniModeRaw "Click" "Invoke-UiModsIniMode" }
    if ($e.ContainsKey("ModsIniRevert")) { Add-UiHandler $e.ModsIniRevert "Click" "Invoke-UiModsIniRevert" }
    if ($e.ContainsKey("ModsIniOpenFolder")) { Add-UiHandler $e.ModsIniOpenFolder "Click" "Invoke-UiModsIniOpenFolder" }
    if ($e.ContainsKey("ModsIniSave")) { Add-UiHandler $e.ModsIniSave "Click" "Invoke-UiModsIniSave" }
    if ($e.ContainsKey("ModsCatalogRefresh")) { Add-UiHandler $e.ModsCatalogRefresh "Click" "Invoke-UiModsCatalogRefresh" }
    if ($e.ContainsKey("ModsCatalogSearch")) { Add-UiHandler $e.ModsCatalogSearch "TextChanged" "Invoke-UiModsCatalogFilter" }
    if ($e.ContainsKey("ModsCatalogVerifiedOnly")) {
        foreach ($ev in "Checked", "Unchecked") { Add-UiHandler $e.ModsCatalogVerifiedOnly $ev "Invoke-UiModsCatalogFilter" }
    }
    foreach ($sp in "ModsSrcAll", "ModsSrcCurated", "ModsSrcPortwatch", "ModsSrcCommunity") {
        if ($e.ContainsKey($sp)) { Add-UiHandler $e[$sp] "Click" "Invoke-UiModsCatalogSourceFilter" }
    }
    foreach ($cp in "ModsCatAll", "ModsCatMenus", "ModsCatGraphics", "ModsCatFun", "ModsCatFixes", "ModsCatMultiplayer", "ModsCatHooks", "ModsCatOther") {
        if ($e.ContainsKey($cp)) { Add-UiHandler $e[$cp] "Click" "Invoke-UiModsCatalogCategoryFilter" }
    }
    if ($e.ContainsKey("PortwatchRefresh")) { Add-UiHandler $e.PortwatchRefresh "Click" "Invoke-UiPortwatchRefresh" }
    if ($e.ContainsKey("PortwatchOpenSite")) { Add-UiHandler $e.PortwatchOpenSite "Click" "Invoke-UiPortwatchOpenUrl" }
    if ($e.ContainsKey("PortwatchReportTest")) { Add-UiHandler $e.PortwatchReportTest "Click" "Invoke-UiPortwatchOpenUrl" }
    if ($e.ContainsKey("DisplayMonitorPicker")) { Add-UiHandler $e.DisplayMonitorPicker "SelectionChanged" "Invoke-UiMonitorPicked" }
    if ($e.ContainsKey("DisplayHdrRefresh")) { Add-UiHandler $e.DisplayHdrRefresh "Click" "Invoke-UiDisplayRefresh" }
    if ($e.ContainsKey("OpenBindingsEditorBtn")) { Add-UiHandler $e.OpenBindingsEditorBtn "Click" "Invoke-UiOpenBindingsEditor" }
    if ($e.ContainsKey("BenchImportA")) { Add-UiHandler $e.BenchImportA "Click" "Invoke-UiBenchImport" }
    if ($e.ContainsKey("BenchImportB")) { Add-UiHandler $e.BenchImportB "Click" "Invoke-UiBenchImport" }
    if ($e.ContainsKey("BenchExportJson")) { Add-UiHandler $e.BenchExportJson "Click" "Invoke-UiBenchExportJson" }
    foreach ($st in "SavesTabBtnBackups", "SavesTabBtnLibrary", "SavesTabBtnFolders") {
        if ($e.ContainsKey($st)) { Add-UiHandler $e[$st] "Click" "Invoke-UiSavesSubTab" }
    }
    if ($e.ContainsKey("ManagedBackupNow")) { Add-UiHandler $e.ManagedBackupNow "Click" "Invoke-UiManagedBackupNow" }
    if ($e.ContainsKey("ManagedBackupLock")) { Add-UiHandler $e.ManagedBackupLock "Click" "Invoke-UiManagedBackupToggleLock" }
    if ($e.ContainsKey("ManagedBackupRestore")) { Add-UiHandler $e.ManagedBackupRestore "Click" "Invoke-UiManagedBackupRestore" }
    if ($e.ContainsKey("SaveExportBtn")) { Add-UiHandler $e.SaveExportBtn "Click" "Invoke-UiSaveExportLibrary" }
    if ($e.ContainsKey("SaveImportLibBtn")) { Add-UiHandler $e.SaveImportLibBtn "Click" "Invoke-UiSaveImportLibrary" }
    if ($e.ContainsKey("SaveReSaveBtn")) { Add-UiHandler $e.SaveReSaveBtn "Click" "Invoke-UiReSaveOriginal" }
    if ($e.ContainsKey("CuratedSavesRefreshBtn")) { Add-UiHandler $e.CuratedSavesRefreshBtn "Click" "Invoke-UiCuratedSavesRefresh" }
    if ($e.ContainsKey("CuratedSaveInstallBtn")) { Add-UiHandler $e.CuratedSaveInstallBtn "Click" "Invoke-UiCuratedSaveInstall" }
    if ($e.ContainsKey("RelocateSavesJunctionBtn")) { Add-UiHandler $e.RelocateSavesJunctionBtn "Click" "Invoke-UiRelocateSavesJunction" }
    if ($e.ContainsKey("SidebarToggle")) { Add-UiHandler $e.SidebarToggle "Click" "Invoke-UiSidebarToggle" }
    if ($e.ContainsKey("ThemePicker")) { Add-UiHandler $e.ThemePicker "SelectionChanged" "Invoke-UiThemeChanged" }
    if ($e.ContainsKey("LanguagePicker")) { Add-UiHandler $e.LanguagePicker "SelectionChanged" "Invoke-UiLanguageChanged" }
    if ($e.ContainsKey("UiScaleSlider")) { Add-UiHandler $e.UiScaleSlider "ValueChanged" "Invoke-UiScaleChanged" }
    if ($e.ContainsKey("StartMaximizedCheck")) {
        foreach ($ev in "Checked", "Unchecked") { Add-UiHandler $e.StartMaximizedCheck $ev "Invoke-UiStartMaximizedChanged" }
    }
    if ($e.ContainsKey("RememberWindowStateCheck")) {
        foreach ($ev in "Checked", "Unchecked") { Add-UiHandler $e.RememberWindowStateCheck $ev "Invoke-UiRememberWindowStateChanged" }
    }
    if ($e.ContainsKey("AutoRuntimesCheck")) {
        foreach ($ev in "Checked", "Unchecked") { Add-UiHandler $e.AutoRuntimesCheck $ev "Invoke-UiAutoRuntimesChanged" }
    }
    if ($e.ContainsKey("OpenWelcomeWizardBtn")) { Add-UiHandler $e.OpenWelcomeWizardBtn "Click" "Invoke-UiOpenWelcomeWizard" }
    if ($e.ContainsKey("OutdatedBannerBtn")) { Add-UiHandler $e.OutdatedBannerBtn "Click" "Invoke-UiUpdateInstall" }
    foreach ($rf in "RelFilterAll", "RelFilterNew", "RelFilterImproved", "RelFilterFixed", "RelFilterChanged") {
        if ($e.ContainsKey($rf)) { Add-UiHandler $e[$rf] "Click" "Invoke-UiRelFilter" }
    }
    if ($e.ContainsKey("RelRefresh")) { Add-UiHandler $e.RelRefresh "Click" "Invoke-UiRelRefresh" }
    if ($e.ContainsKey("SetupRefresh")) { Add-UiHandler $e.SetupRefresh "Click" "Invoke-UiSetupRefresh" }
    if ($e.ContainsKey("SetupApplyAll")) { Add-UiHandler $e.SetupApplyAll "Click" "Invoke-UiSetupApplyAll" }
    if ($e.ContainsKey("SetupZipLogs")) { Add-UiHandler $e.SetupZipLogs "Click" "Invoke-UiSetupZipLogs" }
    if ($e.ContainsKey("SetupSaveRefresh")) { Add-UiHandler $e.SetupSaveRefresh "Click" "Invoke-UiSetupSaveRefresh" }
    if ($e.ContainsKey("SetupSaveBrowse")) { Add-UiHandler $e.SetupSaveBrowse "Click" "Invoke-UiSetupSaveBrowse" }
    if ($e.ContainsKey("SetupSaveImport")) { Add-UiHandler $e.SetupSaveImport "Click" "Invoke-UiSetupSaveImport" }
    if ($e.ContainsKey("SavesPageOpen")) { Add-UiHandler $e.SavesPageOpen "Click" "Invoke-UiSavesPageOpen" }
    if ($e.ContainsKey("ModsRefresh")) { Add-UiHandler $e.ModsRefresh "Click" "Invoke-UiModsRefresh" }
    if ($e.ContainsKey("ModsCheckUpdates")) { Add-UiHandler $e.ModsCheckUpdates "Click" "Invoke-UiModsCheckUpdates" }
    if ($e.ContainsKey("ModsUpdateAll")) { Add-UiHandler $e.ModsUpdateAll "Click" "Invoke-UiModsUpdateAll" }
    if ($e.ContainsKey("ModsOpen")) { Add-UiHandler $e.ModsOpen "Click" "Invoke-UiModsOpen" }
    if ($e.ContainsKey("ModsExtraDirBrowse")) { Add-UiHandler $e.ModsExtraDirBrowse "Click" "Invoke-UiModsExtraDirBrowse" }
    if ($e.ContainsKey("ModsExtraDirClear")) { Add-UiHandler $e.ModsExtraDirClear "Click" "Invoke-UiModsExtraDirClear" }
    if ($e.ContainsKey("ModsDisableAll")) {
        foreach ($ev in "Checked", "Unchecked") { Add-UiHandler $e.ModsDisableAll $ev "Invoke-UiModsDisableAll" }
    }
    if ($e.ContainsKey("UpdateCheck")) { Add-UiHandler $e.UpdateCheck "Click" "Invoke-UiUpdateCheck" }
    if ($e.ContainsKey("UpdateInstall")) { Add-UiHandler $e.UpdateInstall "Click" "Invoke-UiUpdateInstall" }
    if ($e.ContainsKey("UpdateOpen")) { Add-UiHandler $e.UpdateOpen "Click" "Invoke-UiUpdateOpen" }
    if ($e.ContainsKey("GameSettingsSave")) { Add-UiHandler $e.GameSettingsSave "Click" "Invoke-UiGameSettingsSave" }
    if ($e.ContainsKey("GameSettingsReload")) { Add-UiHandler $e.GameSettingsReload "Click" "Invoke-UiGameSettingsReload" }
    if ($e.ContainsKey("GameSettingsOpenFile")) { Add-UiHandler $e.GameSettingsOpenFile "Click" "Invoke-UiGameSettingsOpenFile" }
    if ($e.ContainsKey("GameBrowseBindings")) { Add-UiHandler $e.GameBrowseBindings "Click" "Invoke-UiGameBrowseBindings" }
    if ($e.ContainsKey("GameSettingsReset")) { Add-UiHandler $e.GameSettingsReset "Click" "Invoke-UiGameSettingsReset" }
    if ($e.ContainsKey("GameUseRecommended")) { Add-UiHandler $e.GameUseRecommended "Click" "Invoke-UiApplyDynamicProfile" }
    if ($e.ContainsKey("ShaderHeapApply")) { Add-UiHandler $e.ShaderHeapApply "Click" "Invoke-UiShaderHeapApply" }
    if ($e.ContainsKey("ShaderHeapRefresh")) { Add-UiHandler $e.ShaderHeapRefresh "Click" "Invoke-UiShaderHeapRefresh" }
    if ($e.ContainsKey("ShaderReplaceBrowse")) { Add-UiHandler $e.ShaderReplaceBrowse "Click" "Invoke-UiShaderReplaceBrowse" }
    if ($e.ContainsKey("ShaderReplaceClear")) { Add-UiHandler $e.ShaderReplaceClear "Click" "Invoke-UiShaderReplaceClear" }
    if ($e.ContainsKey("GameRebarRecommend")) { Add-UiHandler $e.GameRebarRecommend "Click" "Invoke-UiRebarRecommend" }
    if ($e.ContainsKey("FrameGenOptiInstall")) { Add-UiHandler $e.FrameGenOptiInstall "Click" "Invoke-UiOptiScalerInstall" }
    if ($e.ContainsKey("FrameGenOptiSetup")) { Add-UiHandler $e.FrameGenOptiSetup "Click" "Invoke-UiOptiScalerSetup" }
    if ($e.ContainsKey("FrameGenOptiDownload")) { Add-UiHandler $e.FrameGenOptiDownload "Click" "Invoke-UiOptiScalerDownload" }
    if ($e.ContainsKey("FrameGenOptiRemove")) { Add-UiHandler $e.FrameGenOptiRemove "Click" "Invoke-UiOptiScalerRemove" }
    if ($e.ContainsKey("FrameGenMfgFetch")) { Add-UiHandler $e.FrameGenMfgFetch "Click" "Invoke-UiAddonFetch" }
    if ($e.ContainsKey("FrameGenMfgBrowse")) { Add-UiHandler $e.FrameGenMfgBrowse "Click" "Invoke-UiMfgUnlockerBrowse" }
    if ($e.ContainsKey("FrameGenMfgClear")) { Add-UiHandler $e.FrameGenMfgClear "Click" "Invoke-UiMfgUnlockerClear" }
    if ($e.ContainsKey("FrameGenStreamlineFetch")) { Add-UiHandler $e.FrameGenStreamlineFetch "Click" "Invoke-UiAddonFetch" }
    if ($e.ContainsKey("FrameGenLatewarpFetch")) { Add-UiHandler $e.FrameGenLatewarpFetch "Click" "Invoke-UiAddonFetch" }
    if ($e.ContainsKey("FrameGenXessFetch")) { Add-UiHandler $e.FrameGenXessFetch "Click" "Invoke-UiAddonFetch" }
    if ($e.ContainsKey("FrameGenMfgRemove")) { Add-UiHandler $e.FrameGenMfgRemove "Click" "Invoke-UiMfgUnlockerRemove" }
    if ($e.ContainsKey("FrameGenAddonsGuide")) { Add-UiHandler $e.FrameGenAddonsGuide "Click" "Invoke-UiAddonsGuide" }
    if ($e.ContainsKey("FrameGenAddonsRefresh")) { Add-UiHandler $e.FrameGenAddonsRefresh "Click" "Invoke-UiAddonsRefresh" }
    if ($e.ContainsKey("UpscalingDlssNrFetch")) { Add-UiHandler $e.UpscalingDlssNrFetch "Click" "Invoke-UiAddonFetch" }
    if ($e.ContainsKey("UpscalingDlssNrCompatFetch")) { Add-UiHandler $e.UpscalingDlssNrCompatFetch "Click" "Invoke-UiAddonFetch" }
    if ($e.ContainsKey("UpscalingDlssRrFetch")) { Add-UiHandler $e.UpscalingDlssRrFetch "Click" "Invoke-UiAddonFetch" }
    if ($e.ContainsKey("UpscalingDlssInt8Fetch")) { Add-UiHandler $e.UpscalingDlssInt8Fetch "Click" "Invoke-UiAddonFetch" }
    if ($e.ContainsKey("UpscalingXessFetch")) { Add-UiHandler $e.UpscalingXessFetch "Click" "Invoke-UiAddonFetch" }
    if ($e.ContainsKey("ProfilePicker")) { Add-UiHandler $e.ProfilePicker "SelectionChanged" "Invoke-UiProfilePicked" }
    if ($e.ContainsKey("ProfileNew")) { Add-UiHandler $e.ProfileNew "Click" "Invoke-UiProfileNew" }
    if ($e.ContainsKey("ProfileRename")) { Add-UiHandler $e.ProfileRename "Click" "Invoke-UiProfileRename" }
    if ($e.ContainsKey("ProfileDelete")) { Add-UiHandler $e.ProfileDelete "Click" "Invoke-UiProfileDelete" }
    if ($e.ContainsKey("ProfileImport")) { Add-UiHandler $e.ProfileImport "Click" "Invoke-UiProfileImport" }
    if ($e.ContainsKey("ProfileExport")) { Add-UiHandler $e.ProfileExport "Click" "Invoke-UiProfileExport" }
    if ($e.ContainsKey("VramFitTrim")) { Add-UiHandler $e.VramFitTrim "Click" "Invoke-UiVramFitTrim" }
    if ($e.ContainsKey("VramFitUndo")) { Add-UiHandler $e.VramFitUndo "Click" "Invoke-UiVramFitUndo" }
    if ($e.ContainsKey("GameSettingsResetAll")) { Add-UiHandler $e.GameSettingsResetAll "Click" "Invoke-UiGameSettingsResetAll" }
    if ($e.ContainsKey("GamePageSegmentHost")) { Add-UiHandler $e.GamePageSegmentHost "SizeChanged" "Invoke-UiGamePageSegmentSized" }
    if ($e.ContainsKey("GameTopicSegmentHost")) { Add-UiHandler $e.GameTopicSegmentHost "SizeChanged" "Invoke-UiGameTopicSegmentSized" }

    # Play
    Add-UiHandler $e.BuildPicker "SelectionChanged" "Invoke-UiBuildPicked"
    Add-UiHandler $e.BuildBrowse "Click" "Invoke-UiBuildBrowse"
    Add-UiHandler $e.BuildRefresh "Click" "Invoke-UiBuildRefresh"
    Add-UiHandler $e.ContainBlock "Click" "Invoke-UiContainBlock"
    Add-UiHandler $e.ContainCheck "Click" "Invoke-UiContainCheck"
    foreach ($ev in "Checked", "Unchecked") {
        Add-UiHandler $e.AdvancedLogging $ev "Invoke-UiPlayOptionChanged"
        if ($e.ContainsKey("PlayKeepLogs")) { Add-UiHandler $e.PlayKeepLogs $ev "Invoke-UiPlayKeepLogsChanged" }
    }
    Add-UiHandler $e.ConsoleX "Checked" "Invoke-UiPlayOptionChanged"
    Add-UiHandler $e.ConsoleS "Checked" "Invoke-UiPlayOptionChanged"
    if ($e.ContainsKey("ConsolePro")) { Add-UiHandler $e.ConsolePro "Checked" "Invoke-UiPlayOptionChanged" }
    if ($e.ContainsKey("ConsoleSegmentHost")) { Add-UiHandler $e.ConsoleSegmentHost "SizeChanged" "Invoke-UiConsoleSegmentSized" }
    if ($e.ContainsKey("ProfileSegmentHost")) { Add-UiHandler $e.ProfileSegmentHost "SizeChanged" "Invoke-UiProfileSegmentSized" }
    if ($e.ContainsKey("PlayerPicker")) { Add-UiHandler $e.PlayerPicker "SelectionChanged" "Invoke-UiPlayOptionChanged" }
    foreach ($ev in "Checked", "Unchecked") {
        if ($e.ContainsKey("ContainmentBypass")) { Add-UiHandler $e.ContainmentBypass $ev "Invoke-UiContainmentBypassChanged" }
        if ($e.ContainsKey("ShowPanel")) { Add-UiHandler $e.ShowPanel $ev "Invoke-UiPlayOptionChanged" }
        if ($e.ContainsKey("FpsOverlay")) { Add-UiHandler $e.FpsOverlay $ev "Invoke-UiPlayOptionChanged" }
        if ($e.ContainsKey("AutoOpenLog")) { Add-UiHandler $e.AutoOpenLog $ev "Invoke-UiPlayOptionChanged" }
        if ($e.ContainsKey("ShowIntro")) { Add-UiHandler $e.ShowIntro $ev "Invoke-UiPlayOptionChanged" }
        if ($e.ContainsKey("ShowIntroMusic")) { Add-UiHandler $e.ShowIntroMusic $ev "Invoke-UiPlayOptionChanged" }
        foreach ($opt in "SkipToIIS", "GpuCrashDiagnostics", "AutoMinimize") {
            if ($e.ContainsKey($opt)) { Add-UiHandler $e[$opt] $ev "Invoke-UiPlayOptionChanged" }
        }
    }
    Add-UiHandler $e.LogLevel "SelectionChanged" "Invoke-UiPlayOptionChanged"
    Add-UiHandler $e.SaveChoice "SelectionChanged" "Invoke-UiPlayOptionChanged"
    Add-UiHandler $e.PresetPicker "SelectionChanged" "Invoke-UiPresetPicked"
    Add-UiHandler $e.Launch "Click" "Invoke-UiLaunch"
    Add-UiHandler $e.Stop "Click" "Invoke-UiStop"
    Add-UiHandler $e.LockCheck "Click" "Invoke-UiLockCheck"
    if ($e.ContainsKey("CopyArgv")) { Add-UiHandler $e.CopyArgv "Click" "Invoke-UiCopyArgv" }
    if ($e.ContainsKey("ApplyDynamicProfile")) { Add-UiHandler $e.ApplyDynamicProfile "Click" "Invoke-UiApplyDynamicProfile" }
    if ($e.ContainsKey("ResetPlayDefaults")) { Add-UiHandler $e.ResetPlayDefaults "Click" "Invoke-UiResetPlayDefaults" }
    if ($e.ContainsKey("ExportCmd")) { Add-UiHandler $e.ExportCmd "Click" "Invoke-UiExportCmd" }
    if ($e.ContainsKey("ExportPs1")) { Add-UiHandler $e.ExportPs1 "Click" "Invoke-UiExportPs1" }
    if ($e.ContainsKey("PlayCompileShaders")) { Add-UiHandler $e.PlayCompileShaders "Click" "Invoke-UiPreloadStart" }
    if ($e.ContainsKey("OpenRunFolder")) { Add-UiHandler $e.OpenRunFolder "Click" "Invoke-UiOpenRunFolderPlay" }
    if ($e.ContainsKey("RevealLog")) { Add-UiHandler $e.RevealLog "Click" "Invoke-UiRevealLogPlay" }
    if ($e.ContainsKey("RestartSame")) { Add-UiHandler $e.RestartSame "Click" "Invoke-UiRestartSame" }
    if ($e.ContainsKey("PlayBrowse_GameDir")) { Add-UiHandler $e.PlayBrowse_GameDir "Click" "Invoke-UiPlayFolderBrowse" }
    if ($e.ContainsKey("PlayBrowse_SourceDir")) { Add-UiHandler $e.PlayBrowse_SourceDir "Click" "Invoke-UiPlayFolderBrowse" }
    if ($e.ContainsKey("PlayOpen_GameDir")) { Add-UiHandler $e.PlayOpen_GameDir "Click" "Invoke-UiPlayFolderOpen" }
    if ($e.ContainsKey("PlayOpen_SourceDir")) { Add-UiHandler $e.PlayOpen_SourceDir "Click" "Invoke-UiPlayFolderOpen" }
    if ($e.ContainsKey("PlayFolder_GameDir")) {
        Add-UiHandler $e.PlayFolder_GameDir "GotFocus" "Invoke-UiFolderBoxFocus"
        Add-UiHandler $e.PlayFolder_GameDir "LostFocus" "Invoke-UiPlayFolderCommit"
    }
    if ($e.ContainsKey("PlayFolder_SourceDir")) {
        Add-UiHandler $e.PlayFolder_SourceDir "GotFocus" "Invoke-UiFolderBoxFocus"
        Add-UiHandler $e.PlayFolder_SourceDir "LostFocus" "Invoke-UiPlayFolderCommit"
    }

    # Game files (Hash Check)
    Add-UiHandler $e.CheckRun "Click" "Invoke-UiCheckRun"
    if ($e.ContainsKey("CheckBrowseGame")) { Add-UiHandler $e.CheckBrowseGame "Click" "Invoke-UiCheckBrowseGame" }
    Add-UiRoutedHandler $e.CheckRows ([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent) "Invoke-UiCopyHash"

    # Build & Tools
    Add-UiHandler $e.CompileSourceEdit "Click" "Invoke-UiGoSettings"
    Add-UiHandler $e.CompileRecheck "Click" "Invoke-UiCompileRecheck"
    Add-UiHandler $e.ProfileDiag "Checked" "Invoke-UiProfileChanged"
    Add-UiHandler $e.ProfileRelease "Checked" "Invoke-UiProfileChanged"
    Add-UiHandler $e.CompileStart "Click" "Invoke-UiCompileStart"
    Add-UiHandler $e.CompileUse "Click" "Invoke-UiCompileUse"
    Add-UiHandler $e.PreloadStart "Click" "Invoke-UiPreloadStart"
    if ($e.ContainsKey("PrepareModePicker")) { Add-UiHandler $e.PrepareModePicker "SelectionChanged" "Invoke-UiPrepareModePicked" }
    if ($e.ContainsKey("PrepareShadersStart")) { Add-UiHandler $e.PrepareShadersStart "Click" "Invoke-UiPrepareShadersStart" }
    if ($e.ContainsKey("PreloadBrowseGame")) { Add-UiHandler $e.PreloadBrowseGame "Click" "Invoke-UiPreloadBrowseGame" }

    # Logs
    Add-UiHandler $e.KeepLogs "Checked" "Invoke-UiKeepLogsChanged"
    Add-UiHandler $e.KeepLogs "Unchecked" "Invoke-UiKeepLogsChanged"
    if ($e.ContainsKey("LogsDirBrowse")) { Add-UiHandler $e.LogsDirBrowse "Click" "Invoke-UiLogsDirBrowse" }
    if ($e.ContainsKey("LogsDirSave")) { Add-UiHandler $e.LogsDirSave "Click" "Invoke-UiSaveLogsDir" }
    if ($e.ContainsKey("LogsDirBox")) {
        Add-UiHandler $e.LogsDirBox "TextChanged" "Invoke-UiLogsDirTextChanged"
        Add-UiHandler $e.LogsDirBox "GotFocus" "Invoke-UiFolderBoxFocus"
        Add-UiHandler $e.LogsDirBox "LostFocus" "Invoke-UiFolderBoxBlur"
    }
    Add-UiHandler $e.RunsOpen "Click" "Invoke-UiRunsOpen"
    Add-UiHandler $e.RunsOpenLog "Click" "Invoke-UiRunsOpenLog"
    Add-UiHandler $e.RunsOpenLast "Click" "Invoke-UiRunsOpenLast"
    Add-UiHandler $e.RunsOpenFolder "Click" "Invoke-UiRunsOpenFolder"
    Add-UiHandler $e.RunsRefresh "Click" "Invoke-UiRunsRefresh"
    Add-UiHandler $e.BackupsOpen "Click" "Invoke-UiBackupsOpen"
    Add-UiHandler $e.DumpLogs "Click" "Invoke-UiDumpLogs"
    if ($e.ContainsKey("ZipBugReport")) { Add-UiHandler $e.ZipBugReport "Click" "Invoke-UiZipBugReport" }
    if ($e.ContainsKey("BackupRestore")) { Add-UiHandler $e.BackupRestore "Click" "Invoke-UiBackupRestore" }

    # Tools command console
    if ($e.ContainsKey("ToolRun")) { Add-UiHandler $e.ToolRun "Click" "Invoke-UiToolRun" }
    if ($e.ContainsKey("ToolCommandPicker")) { Add-UiHandler $e.ToolCommandPicker "SelectionChanged" "Invoke-UiToolCommandPicked" }
    if ($e.ContainsKey("ToolOpenCache")) { Add-UiHandler $e.ToolOpenCache "Click" "Invoke-UiToolOpenCache" }
    if ($e.ContainsKey("ToolOpenData")) { Add-UiHandler $e.ToolOpenData "Click" "Invoke-UiToolOpenData" }
    if ($e.ContainsKey("ToolOpenLogs")) { Add-UiHandler $e.ToolOpenLogs "Click" "Invoke-UiToolOpenLogs" }
    if ($e.ContainsKey("RuntimeSdkRefresh")) { Add-UiHandler $e.RuntimeSdkRefresh "Click" "Invoke-UiRuntimeSdkRefresh" }
    if ($e.ContainsKey("RuntimeSdkFetch")) { Add-UiHandler $e.RuntimeSdkFetch "Click" "Invoke-UiRuntimeFetchAll" }

    # Settings
    foreach ($key in Get-FolderKeys) {
        Add-UiHandler $e["Browse_$key"] "Click" "Invoke-UiFolderBrowse"
        Add-UiHandler $e["Open_$key"] "Click" "Invoke-UiFolderOpen"
        Add-UiHandler $e["Folder_$key"] "TextChanged" "Invoke-UiFolderTextChanged"
        Add-UiHandler $e["Folder_$key"] "GotFocus" "Invoke-UiFolderBoxFocus"
        Add-UiHandler $e["Folder_$key"] "LostFocus" "Invoke-UiFolderBoxBlur"
    }
    Add-UiHandler $e.SavesOpen "Click" "Invoke-UiSavesOpen"
    Add-UiHandler $e.OpenBuilds "Click" "Invoke-UiOpenBuilds"
    Add-UiHandler $e.OpenRuns "Click" "Invoke-UiRunsOpenFolder"
    $saveFoldersBtn = Get-FoldersSaveButton $App
    if ($null -ne $saveFoldersBtn) { Add-UiHandler $saveFoldersBtn "Click" "Invoke-UiFoldersSave" }
    foreach ($ev in "Checked", "Unchecked") {
        Add-UiHandler $e.Evidence $ev "Invoke-UiSafetyChanged"
        Add-UiHandler $e.GuardOn $ev "Invoke-UiSafetyChanged"
        Add-UiHandler $e.BackupOn $ev "Invoke-UiSafetyChanged"
    }
    Add-UiHandler $e.ShotEvery "LostFocus" "Invoke-UiSafetyChanged"
    Add-UiHandler $e.GuardGB "LostFocus" "Invoke-UiSafetyChanged"
    Add-UiHandler $e.BackupKeep "LostFocus" "Invoke-UiSafetyChanged"
    Add-UiHandler $e.LockAdd "Click" "Invoke-UiLockAdd"
    if ($e.ContainsKey("LockBrowse")) { Add-UiHandler $e.LockBrowse "Click" "Invoke-UiLockBrowse" }
    Add-UiHandler $e.LockRemove "Click" "Invoke-UiLockRemove"
    Add-UiHandler $e.SwitchAdd "Click" "Invoke-UiSwitchAdd"
    Add-UiHandler $e.SwitchRemove "Click" "Invoke-UiSwitchRemove"
    Add-UiHandler $e.SwitchReset "Click" "Invoke-UiSwitchReset"
    if ($e.ContainsKey("SwitchImportSettings")) { Add-UiHandler $e.SwitchImportSettings "Click" "Invoke-UiSwitchImport" }
    if ($e.ContainsKey("SwitchExportPreset")) { Add-UiHandler $e.SwitchExportPreset "Click" "Invoke-UiSwitchExport" }
    if ($e.ContainsKey("StemFilter")) { Add-UiHandler $e.StemFilter "TextChanged" "Invoke-UiStemFilterChanged" }
    if ($e.ContainsKey("StemTier")) { Add-UiHandler $e.StemTier "SelectionChanged" "Invoke-UiStemFilterChanged" }
    Add-UiHandler $App.SwitchTable "RowChanged" "Invoke-UiSwitchRowsChanged"
    Add-UiHandler $App.SwitchTable "RowDeleted" "Invoke-UiSwitchRowsChanged"
}

# ---------------------------------------------------------------- window events

function Invoke-BringWindowToFrontOnce($Window) {
    # Brings the launcher window in front of other apps once at startup without keeping it Topmost.
    if ($null -eq $Window) { return }
    try {
        if ($Window.WindowState -eq [System.Windows.WindowState]::Minimized) {
            $Window.WindowState = [System.Windows.WindowState]::Normal
        }
        $Window.Topmost = $true
        [void]$Window.Activate()
        try {
            if ($null -eq ([System.Management.Automation.PSTypeName]"Rebar.ForegroundNative").Type) {
                Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace Rebar {
public static class ForegroundNative {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hWnd);
}
}
'@ -ErrorAction SilentlyContinue
            }
            $helper = New-Object System.Windows.Interop.WindowInteropHelper $Window
            if ($helper.Handle -ne [IntPtr]::Zero -and $null -ne ([System.Management.Automation.PSTypeName]"Rebar.ForegroundNative").Type) {
                [void][Rebar.ForegroundNative]::BringWindowToTop($helper.Handle)
                [void][Rebar.ForegroundNative]::SetForegroundWindow($helper.Handle)
            }
        } catch { }
        $Window.Topmost = $false
        [void]$Window.Focus()
    } catch {
        try { $Window.Topmost = $false } catch { }
    }
}

function Invoke-UiWindowLoaded($App, $Control, $Info) {
    if (-not [bool]$App.Headless) { Invoke-BringWindowToFrontOnce $App.Window }
    if ($App.Animate) {
        # The motion is made ready before the first frame, so the window fades in already moving.
        Start-UiAmbientMotion $App -Prepare
        # With the intro covering the window, the intro is the entrance: the launcher's own
        # fade and slide would only move the intro's backdrop.
        $introUp = [bool]$App.IntroHeld -or ($null -ne $App.Intro -and [bool]$App.Intro.Running)
        if (-not $introUp) {
            Set-UiAnimation -Target $App.Root -Property ([System.Windows.UIElement]::OpacityProperty) -From 0 -To 1 -Ms 480
            Set-UiAnimation -Target $App.Root.RenderTransform -Property ([System.Windows.Media.TranslateTransform]::YProperty) -From 22 -To 0 -Ms 560 -Ease
        }
        Start-UiAmbientMotion $App
    }
    $App.RunTimer.Start()
    $App.PollTimer.Start()
    Apply-UiShellPreferences $App
    Update-PlaytimeUi $App
    if (-not [bool]$App.Headless -and [bool]$App.Settings.GamepadNavEnabled) {
        try {
            $App.Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::ApplicationIdle, [Action]{
                $a = Get-RebarApp
                if ($null -ne $a) { Start-RebarGamepadNavigation $a }
            }) | Out-Null
        } catch { }
    }
    if (-not [bool]$App.Headless) { Start-UiUpdateCheck $App $true }
    if ($App.OfferLegacyRoot -ne "") { Request-LegacyRoot $App }
    if ($App.Notes.Count -gt 0) {
        [void](Show-RebarDialog -Title "Saved settings reset" -Kind "warn" -Message "Some saved values were invalid and reset to defaults. Review them in Settings." -Details ($App.Notes -join "`r`n"))
    }
}

function Find-UiNamedVisuals($Root, [string]$Name) {
    $found = New-Object System.Collections.Generic.List[object]
    $seen = New-Object 'System.Collections.Generic.HashSet[int]'
    function Walk($el) {
        if ($null -eq $el) { return }
        if ($el -is [System.Windows.FrameworkElement]) {
            $match = ([string]$el.Name -eq $Name) -or ([string]$el.Tag -eq $Name)
            if ($match -and $seen.Add($el.GetHashCode())) { [void]$found.Add($el) }
        }
        try {
            $n = [System.Windows.Media.VisualTreeHelper]::GetChildrenCount($el)
            for ($i = 0; $i -lt $n; $i++) { Walk ([System.Windows.Media.VisualTreeHelper]::GetChild($el, $i)) }
        } catch { }
    }
    Walk $Root
    $found
}

function Start-UiFlowTranslate($Transform, [double]$From, [double]$To, [int]$Ms, [string]$Axis = "X") {
    if ($null -eq $Transform) { return }
    $app = Get-RebarApp
    if ($null -eq $app -or -not $app.Animate) { return }
    $anim = New-Object System.Windows.Media.Animation.DoubleAnimation
    $anim.From = $From
    $anim.To = $To
    $anim.Duration = New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds($Ms))
    $anim.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
    if ($Axis -eq "Y") {
        Add-UiAnimationOrHold $Transform ([System.Windows.Media.TranslateTransform]::YProperty) $anim
    } else {
        Add-UiAnimationOrHold $Transform ([System.Windows.Media.TranslateTransform]::XProperty) $anim
    }
}

function Start-UiFlowDrift($Transform, [double]$By, [int]$Ms, [string]$Axis = "X") {
    # Cumulative drift has no per-loop snap: each cycle continues from the previous endpoint.
    if ($null -eq $Transform) { return }
    $app = Get-RebarApp
    if ($null -eq $app -or -not $app.Animate) { return }
    $anim = New-Object System.Windows.Media.Animation.DoubleAnimation
    $anim.By = $By
    $anim.Duration = New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds($Ms))
    $anim.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
    $anim.IsCumulative = $true
    if ($Axis -eq "Y") {
        Add-UiAnimationOrHold $Transform ([System.Windows.Media.TranslateTransform]::YProperty) $anim
    } else {
        Add-UiAnimationOrHold $Transform ([System.Windows.Media.TranslateTransform]::XProperty) $anim
    }
}

function Register-UiContinuousFlow($Transform, [int]$Ms, [string]$Axis = "X", [double]$Offset = 0.0) {
    # Back to animation-driven flow for reliability in this host: cumulative drift keeps movement continuous.
    if ($null -eq $Transform) { return }
    $app = Get-RebarApp
    if ($null -eq $app -or -not $app.Animate) { return }
    if ($Ms -le 0) { return }
    if ($Transform.IsFrozen) { return }
    if ($Axis -eq "Y") { $Transform.Y = -1.0 * $Offset }
    else { $Transform.X = -1.0 * $Offset }
    Start-UiFlowDrift $Transform -1.0 $Ms $Axis
}

function Test-UiBrushIsFlowing($Brush) {
    -not $Brush.IsFrozen -and $Brush.RelativeTransform -is [System.Windows.Media.TranslateTransform] `
        -and ($Brush -is [System.Windows.Media.LinearGradientBrush] -or $Brush -is [System.Windows.Media.DrawingBrush])
}

function Stop-UiBrushFlow($Brush) {
    # Static Pad LinearGradientBrush - kills Repeat/tile seams on dark backgrounds.
    if ($null -eq $Brush) { return $null }
    if ($Brush -is [System.Management.Automation.PSObject]) { $Brush = $Brush.PSObject.BaseObject }
    if ($Brush -is [System.Windows.Media.LinearGradientBrush]) {
        $static = $Brush.Clone()
        $static.RelativeTransform = $null
        $static.SpreadMethod = [System.Windows.Media.GradientSpreadMethod]::Pad
        return , (ConvertTo-UiBrush $static)
    }
    $null
}

function ConvertTo-UiBrush($Value) {
    # PowerShell wraps New-Object results in PSObject; WPF Background/Fill reject that cast.
    if ($null -eq $Value) { return $null }
    if ($Value -is [System.Management.Automation.PSObject]) { $Value = $Value.PSObject.BaseObject }
    if ($Value -isnot [System.Windows.Media.Brush]) {
        throw "Expected a WPF Brush, got $($Value.GetType().FullName)"
    }
    [System.Windows.Media.Brush]$Value
}

function Add-UiGradientStops($Brush, $Stops) {
    foreach ($s in $Stops) {
        [void]$Brush.GradientStops.Add((New-Object System.Windows.Media.GradientStop $s.C, $s.O))
    }
}

function Get-UiFlowDurationMs($Brush, [int]$BaseMs) {
    # Scale duration by gradient span so long/wide looks move proportionally slower and short looks faster.
    if ($null -eq $Brush -or $Brush -isnot [System.Windows.Media.LinearGradientBrush]) { return $BaseMs }
    $dx = [Math]::Abs($Brush.EndPoint.X - $Brush.StartPoint.X)
    $dy = [Math]::Abs($Brush.EndPoint.Y - $Brush.StartPoint.Y)
    $span = [Math]::Sqrt(($dx * $dx) + ($dy * $dy))
    if ($span -lt 0.75) { $span = 0.75 }
    $stopFactor = 1.0 + ([Math]::Max(0, $Brush.GradientStops.Count - 3) * 0.04)
    $ms = [int]([Math]::Round($BaseMs * $span * $stopFactor))
    if ($ms -lt 3200) { return 3200 }
    if ($ms -gt 22000) { return 22000 }
    $ms
}

function New-UiAccentFlowBrush([string]$Kind = "Sunset") {
    # LinearGradientBrush + Repeat with matching end colors.
    # Keep the loop smooth and readable (no hard seam, no harsh banding).
    $pink = [System.Windows.Media.Color]::FromRgb(0xFF, 0x4F, 0xA3)
    $teal = [System.Windows.Media.Color]::FromRgb(0x5C, 0xEB, 0xFF)
    $soft = [System.Windows.Media.Color]::FromRgb(0xF4, 0x84, 0xCC)
    $mid = [System.Windows.Media.Color]::FromRgb(0xB8, 0x8A, 0xF0)
    $grad = New-Object System.Windows.Media.LinearGradientBrush
    $grad.MappingMode = [System.Windows.Media.BrushMappingMode]::RelativeToBoundingBox
    $grad.SpreadMethod = [System.Windows.Media.GradientSpreadMethod]::Repeat
    # Soft pink->teal->pink loop (offset 0 == offset 1) - seamless when RelativeTransform scrolls.
    $loop = @(
        @{ C = $pink; O = 0.0 },
        @{ C = $mid; O = 0.25 },
        @{ C = $teal; O = 0.5 },
        @{ C = $soft; O = 0.75 },
        @{ C = $pink; O = 1.0 }
    )
    switch ($Kind) {
        "SunsetDiagonal" {
            # Mild diagonal; steep diagonals looked "upside down" once scrolled.
            $grad.StartPoint = New-Object System.Windows.Point 0, 0
            $grad.EndPoint = New-Object System.Windows.Point 1.65, 0.22
            Add-UiGradientStops $grad $loop
        }
        "RowPick" {
            # Segment chips are short: keep teal as a plateau so pink does not dominate the scroll.
            $grad.StartPoint = New-Object System.Windows.Point 0, 0
            $grad.EndPoint = New-Object System.Windows.Point 1.4, 0
            $aPink = [System.Windows.Media.Color]::FromArgb(0xB0, 0xFF, 0x4F, 0xA3)
            $aTeal = [System.Windows.Media.Color]::FromArgb(0xB0, 0x5C, 0xEB, 0xFF)
            Add-UiGradientStops $grad @(
                @{ C = $aPink; O = 0.0 },
                @{ C = $aTeal; O = 0.22 },
                @{ C = $aTeal; O = 0.5 },
                @{ C = $aPink; O = 0.78 },
                @{ C = $aPink; O = 1.0 }
            )
        }
        "EdgeFlow" {
            $grad.StartPoint = New-Object System.Windows.Point 0, 0
            $grad.EndPoint = New-Object System.Windows.Point 1.5, 0
            $dim = [System.Windows.Media.Color]::FromArgb(0x70, 0x5A, 0x45, 0x78)
            $ePink = [System.Windows.Media.Color]::FromArgb(0x90, 0xFF, 0x4F, 0xA3)
            $eTeal = [System.Windows.Media.Color]::FromArgb(0x90, 0x5C, 0xEB, 0xFF)
            Add-UiGradientStops $grad @(
                @{ C = $dim; O = 0.0 }, @{ C = $ePink; O = 0.35 }, @{ C = $eTeal; O = 0.7 }, @{ C = $dim; O = 1.0 }
            )
        }
        "SunsetLoop" {
            # Hairline bars: slightly shorter span keeps color travel obvious without harsh jumps.
            $grad.StartPoint = New-Object System.Windows.Point 0, 0
            $grad.EndPoint = New-Object System.Windows.Point 1.35, 0
            Add-UiGradientStops $grad $loop
        }
        default {
            # Sunset / SunsetLoop - Primary + accent bars
            $grad.StartPoint = New-Object System.Windows.Point 0, 0
            $grad.EndPoint = New-Object System.Windows.Point 1.75, 0
            Add-UiGradientStops $grad $loop
        }
    }
    $tx = New-Object System.Windows.Media.TranslateTransform
    $grad.RelativeTransform = $tx
    , (ConvertTo-UiBrush $grad)
}

function Set-UiResourceBrush($Root, [string]$Key, $Brush) {
    if ($null -eq $Root -or $null -eq $Root.Resources) { return }
    $Brush = ConvertTo-UiBrush $Brush
    if ($Root.Resources.Contains($Key)) { $Root.Resources[$Key] = $Brush; return }
    foreach ($rd in @($Root.Resources.MergedDictionaries)) {
        if ($rd.Contains($Key)) { $rd[$Key] = $Brush; return }
    }
    $Root.Resources[$Key] = $Brush
}

function Start-UiThemeGradientFlowsOnRoot($App, $Root) {
    # Shared DynamicResource accents - every Primary / Launch / Series X / dropdown selection uses these.
    if ($null -eq $App -or $null -eq $Root -or -not $App.Animate) { return }
    foreach ($key in @("CardFill", "CardFillHot", "NightSky", "RailWash", "AmbientWash")) {
        try {
            $src = $Root.TryFindResource($key)
            $static = Stop-UiBrushFlow $src
            if ($null -ne $static) { Set-UiResourceBrush $Root $key $static }
        } catch { }
    }
    # Base times; each brush gets proportional timing from its span/look.
    $keys = @(
        @{ Key = "Sunset"; Kind = "Sunset"; BaseMs = 4200; Offset = 0.08 },
        @{ Key = "SunsetLoop"; Kind = "SunsetLoop"; BaseMs = 3600; Offset = 0.31 },
        @{ Key = "SunsetDiagonal"; Kind = "SunsetDiagonal"; BaseMs = 4600; Offset = 0.19 },
        @{ Key = "RowPick"; Kind = "RowPick"; BaseMs = 3900; Offset = 0.57 },
        @{ Key = "EdgeFlow"; Kind = "EdgeFlow"; BaseMs = 5200; Offset = 0.27 }
    )
    foreach ($item in $keys) {
        try {
            $live = New-UiAccentFlowBrush $item.Kind
            $ms = Get-UiFlowDurationMs $live ([int]$item.BaseMs)
            Register-UiContinuousFlow $live.RelativeTransform $ms "X" ([double]$item.Offset)
            Set-UiResourceBrush $Root $item.Key $live
        } catch { }
    }
}

function Start-UiThemeGradientFlows($App) {
    Start-UiThemeGradientFlowsOnRoot $App $App.Root
}

function Start-UiDialogAccentFlows($App, $Root) {
    # Dialogs parse Theme.xaml into their own tree, so Primary / FlowBand stay on the static
    # Sunset brushes unless we mint flowing copies the same way the main window does.
    if ($null -eq $App -or -not $App.Animate -or $null -eq $Root) { return }
    Start-UiThemeGradientFlowsOnRoot $App $Root
    Start-UiTreeGradientFlows $Root 9000
}

function Start-UiTreeGradientFlows($Root, [int]$Ms = 9000) {
    # Do NOT re-clone Control.Background - that broke every button with Repeat seams.
    # Point FlowBand / FlowEdge at the shared tiled theme brushes only.
    if ($null -eq $Root) { return }
    $app = Get-RebarApp
    if ($null -eq $app -or -not $app.Animate) { return }
    $loop = $null
    $edge = $null
    try { $loop = $Root.TryFindResource("SunsetLoop") } catch { }
    try { $edge = $Root.TryFindResource("EdgeFlow") } catch { }
    if ($null -ne $loop) { $loop = ConvertTo-UiBrush $loop }
    if ($null -ne $edge) { $edge = ConvertTo-UiBrush $edge }
    foreach ($band in (Find-UiNamedVisuals $Root "FlowBand")) {
        if ($null -ne $loop -and $band -is [System.Windows.Shapes.Shape]) { $band.Fill = $loop }
    }
    foreach ($bd in (Find-UiNamedVisuals $Root "FlowEdge")) {
        if ($null -ne $edge -and $bd -is [System.Windows.Controls.Border]) { $bd.BorderBrush = $edge }
    }
}

function Test-UiIntroRunning($App) {
    return $null -ne $App -and $null -ne $App.Intro -and [bool]$App.Intro.Running
}

function Start-UiAmbientMotion($App, [switch]$Prepare) {
    # Smoky blobs + every LinearGradientBrush in theme resources and the visual tree.
    # -Prepare: does the heavy set-up (brush swaps, glow start values) and holds the animations, so
    # it can run while the window is still hidden or covered by the dusk intro. Without it, starts
    # the held animations (preparing first when that has not happened): the UI is never seen
    # before its motion is ready, and the motion starts from where the UI already is.
    if ($null -eq $App -or -not $App.Animate) { return }
    if ([bool]$App.AmbientStarted) { return }
    # The dusk intro owns the first frames. Stop-Intro starts the ambient motion as it dissolves.
    if (-not $Prepare -and (Test-UiIntroRunning $App)) { return }
    if (-not [bool]$App.AmbientPrepared) {
        $App.AmbientPrepared = $true
        $App.AmbientHeld = Invoke-UiWithHeldAnimations $App { Build-UiAmbientMotion $App }
    }
    if ($Prepare) { return }
    $App.AmbientStarted = $true
    Release-UiHeldAnimations $App.AmbientHeld
    $App.AmbientHeld = $null
}

function Build-UiAmbientMotion($App) {
    if ($App.El.ContainsKey("AmbientGlow")) {
        Set-UiAnimation -Target $App.El.AmbientGlow -Property ([System.Windows.UIElement]::OpacityProperty) -From 0.22 -To 0.48 -Ms 5200 -Forever -AutoReverse
    }
    if ($App.El.ContainsKey("AmbientGlow2")) {
        Set-UiAnimation -Target $App.El.AmbientGlow2 -Property ([System.Windows.UIElement]::OpacityProperty) -From 0.14 -To 0.36 -Ms 6800 -Forever -AutoReverse
    }
    if ($App.El.ContainsKey("AmbientGlow3")) {
        Set-UiAnimation -Target $App.El.AmbientGlow3 -Property ([System.Windows.UIElement]::OpacityProperty) -From 0.1 -To 0.3 -Ms 7400 -Forever -AutoReverse
    }
    if ($App.El.ContainsKey("AmbientGlowX")) {
        Start-UiFlowTranslate $App.El.AmbientGlowX -80 140 14000
        $ay = New-Object System.Windows.Media.Animation.DoubleAnimation
        $ay.From = -120; $ay.To = 80
        $ay.Duration = New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds(16000))
        $ay.AutoReverse = $true
        $ay.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
        Add-UiAnimationOrHold $App.El.AmbientGlowX ([System.Windows.Media.TranslateTransform]::YProperty) $ay
    }
    if ($App.El.ContainsKey("AmbientGlow2X")) {
        Start-UiFlowTranslate $App.El.AmbientGlow2X 420 180 18000
        $ay2 = New-Object System.Windows.Media.Animation.DoubleAnimation
        $ay2.From = 180; $ay2.To = 40
        $ay2.Duration = New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds(15000))
        $ay2.AutoReverse = $true
        $ay2.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
        Add-UiAnimationOrHold $App.El.AmbientGlow2X ([System.Windows.Media.TranslateTransform]::YProperty) $ay2
    }
    if ($App.El.ContainsKey("AmbientGlow3X")) {
        Start-UiFlowTranslate $App.El.AmbientGlow3X 80 360 20000
    }
    if ($App.El.ContainsKey("BrandGlow") -and -not [bool]$App.BrandHeld) {
        Set-UiAnimation -Target $App.El.BrandGlow -Property ([System.Windows.UIElement]::OpacityProperty) -From 0.18 -To 0.4 -Ms 3200 -Forever -AutoReverse
    }
    Start-UiThemeGradientFlows $App
    Start-UiTreeGradientFlows $App.Root 9000
    if ($null -ne $App.Window -and -not [object]::ReferenceEquals($App.Window, $App.Root)) {
        Start-UiTreeGradientFlows $App.Window 9000
    }
}

function Test-ShouldAutoCheckGameFiles($App) {
    if ($null -eq $App -or $null -eq $App.Reference -or $null -ne $App.CheckJob) { return $false }
    $gameDir = [string]$App.Folders.GameDir
    if ($gameDir -eq "" -or -not [IO.File]::Exists((Get-RebarPaths $App.Folders).GameExe)) { return $false }
    if ($null -ne $App.CheckResult) { return $false }
    Test-GameCheckNeeded $App.CheckCache $App.Reference $gameDir
}

function Complete-UiBootStatus($App) {
    # Status work that used to run before ShowDialog. Headless and tests still call this
    # as one shot. A live window uses Invoke-UiBootSlice so the intro and page switches stay smooth.
    if ($null -eq $App) { return }
    if ([bool]$App.Headless -or $null -eq $App.Root) {
        if (-not $App.BootStatusPending -and [int]$App.BootSlice -ge 5) { return }
        $App.BootStatusPending = $false
        $App.BootSlice = 0
        while ([int]$App.BootSlice -lt 5) { [void](Invoke-UiBootSlice $App) }
        return
    }
    Start-UiDeferredBoot $App
}

function Start-UiDeferredBoot($App) {
    if ($null -eq $App -or -not $App.BootStatusPending) { return }
    if (Test-UiIntroRunning $App) { return }
    $App.BootStatusPending = $false
    $App.BootSlice = 0
    Invoke-UiBootSlice $App
}

function Invoke-UiBootSlice($App) {
    # One piece of startup status per turn, so a page click can paint between them.
    if ($null -eq $App) { return }
    $step = [int]$App.BootSlice
    try {
        switch ($step) {
            0 {
                if ($null -eq $App.Builds -or @($App.Builds).Count -eq 0) { Update-BuildList $App }
                Set-CheckView $App
                Update-GameFilesStatus $App
                Update-ShaderStatus $App
            }
            1 {
                Update-D3d12Status $App
                Update-RuntimeSdkStatus $App
                try { [void](Get-RebarJobSessionState ([string]$App.AppRoot)) } catch { }
            }
            2 { Start-UiModsSync $App }
            3 {
                Update-LogsView $App
                Update-Memory $App
                Update-LockState $App
                Update-ReadyState $App
            }
            4 {
                if (-not $App.Headless) {
                    if (Test-ShouldAutoCheckGameFiles $App) { [void](Start-UiGameCheck $App) }
                    if (-not (Test-UiIntroRunning $App)) {
                        if (Test-ShouldShowD3d12Notice $App) { Show-D3d12InstallNotice $App }
                        if (Test-ShouldShowRuntimeSdkNotice $App) { Show-RuntimeSdkNotice $App }
                    }
                    # The Game Settings row catalog is a one-time build; do it while the window is idle
                    # so opening that page does not pay for it.
                    if ($null -ne $App.Root) {
                        $App.Root.Dispatcher.BeginInvoke([Action]{
                            try { [void](Get-GameSettingRows) } catch { }
                        }, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle) | Out-Null
                        $App.Root.Dispatcher.BeginInvoke([Action]{
                            try {
                                $a = Get-RebarApp
                                if ($null -ne $a) {
                                    $src = [string]$a.Folders.SourceDir
                                    if ($null -eq $a.Prereqs -or $a.Prereqs.Source -ne $src) { $a.Prereqs = @{ Source = $src; Missing = @(Get-CompileMissing $src) } }
                                }
                            } catch { }
                        }, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle) | Out-Null
                        $App.Root.Dispatcher.BeginInvoke([Action]{
                            try {
                                $a = Get-RebarApp
                                if ($null -ne $a) { $a["Monitors"] = @(Get-DisplayMonitors); $a["MonitorsAt"] = [datetime]::UtcNow }
                            } catch { }
                        }, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle) | Out-Null
                    }
                }
            }
        }
    } catch {
        try { Show-RebarError $_ } catch { }
    }
    $App.BootSlice = $step + 1
    if ([int]$App.BootSlice -lt 5 -and -not [bool]$App.Headless -and $null -ne $App.Root) {
        $App.Root.Dispatcher.BeginInvoke([Action]{
            $a = Get-RebarApp
            if ($null -eq $a) { return }
            Invoke-UiBootSlice $a
        }, [System.Windows.Threading.DispatcherPriority]::Background) | Out-Null
    }
}

function Start-UiModsSync($App) {
    # Puts the managed mods beside the selected build. A live window does the file work in a
    # background runspace, so the Mods page and every other page stay responsive meanwhile.
    $exe = [string]$App.Settings.Exe
    if ([bool]$App.Headless -or $null -eq $App.Root) {
        try { Sync-RebarManagedMods $exe } catch { }
        return
    }
    if ([bool]$App.ModsPageSyncing) { $App.ModsSyncAgain = $true; return }
    if ($null -ne $App.Jobs -and @($App.Jobs.ToArray() | Where-Object { [string]$_.Name -like "install-*" }).Count -gt 0) { $App.ModsSyncAgain = $true; return }
    $App.ModsPageSyncing = $true
    $App.ModsSyncAgain = $false
    [void](Start-UiJob $App "mods-sync" 'param($exePath) try { Sync-RebarManagedMods $exePath } catch { }; [pscustomobject]@{ Ok = $true }' @($exe) "Complete-UiModsSyncJob")
}

function Request-UiModsSync($App) {
    if ($null -eq $App -or $null -eq $App.Settings) { return }
    Start-UiModsSync $App
}

function Complete-UiModsSyncJob($App, $Result, [string]$ErrorText) {
    $App.ModsPageSyncing = $false
    if ($null -ne $App -and $App.ContainsKey("ModsSyncAgain") -and [bool]$App.ModsSyncAgain) {
        $App.ModsSyncAgain = $false
        Start-UiModsSync $App
    }
    if ($null -eq $App -or [string]$App.Page -ne "Mods") { return }
    try {
        $App.ModsPageSnapshotStale = $true
        Start-UiModsPageLoad $App -Force
        if (-not [bool]$App.ModsUpdateChecked -and -not [bool]$App.ModsUpdateChecking) { Start-UiModsUpdateCheck $App }
    } catch { }
}

function Complete-UiStartupUi($App) {
    # Dusk intro + first-run cards. Interactive starts call this before the window is shown so
    # the intro is the first paint; ContentRendered may call it again as a no-op.
    if ($null -eq $App -or -not $App.StartupUiPending) { return }
    $App.StartupUiPending = $false
    $shown = $false
    # The glows and gradient flows are made ready now, while nothing is on screen, so the dusk
    # intro is not slowed by it and the launcher is never seen before its motion is ready.
    if ($App.Animate) { try { Start-UiAmbientMotion $App -Prepare } catch { } }
    try { $shown = [bool](Show-Intro $App) }
    finally {
        # Uncover the launcher if the intro did not start (or failed while building its scene).
        if (-not $shown) { Exit-IntroHold $App }
    }
    $App.IntroHeld = $false
    if (-not $shown) {
        Request-UiRecommendationPrompt $App
    }
}

function Invoke-UiWindowContentRendered($App, $Control, $Info) {
    # Layout sizes are final here - accent strips need ActualWidth for the 2x slide.
    # Ambient motion and status probes wait until the dusk intro finishes, so they do not stall it.
    if ($App.Animate -and -not (Test-UiIntroRunning $App)) { Start-UiAmbientMotion $App }
    if ($App.StartupUiPending -or $App.BootStatusPending) {
        $kick = New-Object System.Windows.Threading.DispatcherTimer
        $kick.Interval = [TimeSpan]::FromMilliseconds(1)
        $kick.add_Tick({
                param($sender, $e)
                try { $sender.Stop() } catch { }
                $a = Get-RebarApp
                if ($null -eq $a) { return }
                Complete-UiStartupUi $a
                if ($a.BootStatusPending -and -not (Test-UiIntroRunning $a)) { Start-UiDeferredBoot $a }
            })
        $kick.Start()
        return
    }
    if (-not $App.Headless -and -not (Test-UiIntroRunning $App)) {
        if (Test-ShouldAutoCheckGameFiles $App) { [void](Start-UiGameCheck $App) }
        if (Test-ShouldShowD3d12Notice $App) { Show-D3d12InstallNotice $App }
        if (Test-ShouldShowRuntimeSdkNotice $App) { Show-RuntimeSdkNotice $App }
    }
}

function Invoke-UiWindowActivated($App, $Control, $Info) {
    if ($null -ne $App.D3d12 -and -not $App.D3d12.Enabled) { Update-D3d12Status $App }
}

function Request-LegacyRoot($App) {
    # First start only: offer the old launcher's work folder, which holds its builds.
    $legacy = $App.OfferLegacyRoot
    $App.OfferLegacyRoot = ""
    $answer = Show-RebarDialog -Title "Use the old work folder?" -Kind "question" -Buttons @("Use $legacy", "Keep $($App.Folders.Root)") `
        -Message "$legacy holds builds from the old launcher. Rebar can use it as its work folder (builds, runs, cache and data), or start fresh in $($App.Folders.Root)."
    $folders = $App.Folders
    if ($answer -eq "Use $legacy") {
        $folders = [ordered]@{}
        foreach ($k in Get-FolderKeys) { $folders[$k] = $App.Folders[$k] }
        $folders.Root = $legacy; $folders.DataDir = ""; $folders.CacheDir = ""
        $folders = Resolve-FolderDefaults $folders
    }
    Set-AppFolders $App $folders -ReloadSettings
}

function Invoke-UiWindowClosing($App, $Control, $Info) {
    if ($null -ne $App.IntroTimer) { $App.IntroTimer.Stop() }
    if ($null -ne $App.IntroHideTimer) { $App.IntroHideTimer.Stop() }
    Complete-IntroMusicVolumeSave $App
    Stop-IntroMusic $App
    if ($null -ne $App.Run -and $App.Run.Started -and -not $App.Run.Completed) {
        $answer = Show-RebarDialog -Title "The game is still running" -Kind "warn" -Buttons @("End it and close", "Keep it running") `
            -Message ("Closing Rebar ends the game and every process it started" + $(if ($App.Run.Dir -ne "") { ", then saves the run result." } else { "." }))
        if ($answer -ne "End it and close") { $Info.Cancel = $true; return }
        # The timer keeps ticking under the dialog: the game may have ended meanwhile.
        if (-not $App.Run.Completed) {
            Stop-Run $App.Run "launcher closed"
            [void](Complete-Run $App.Run)
        }
    }
    Save-UiWindowPlacement $App
    Read-PlayView $App
    Read-SwitchGrid $App
    Save-AppSettings $App
}

function Invoke-UiWindowClosed($App, $Control, $Info) {
    # Closing was not cancelled.
}

function Invoke-UiWindowStateChanged($App, $Control, $Info) {
    # A maximised chrome-less window hangs over the screen edge by the resize border.
    if ($App.Window.WindowState -eq "Maximized") { $App.Root.Margin = New-Object System.Windows.Thickness 7; $App.El.BtnMax.Content = [string][char]0xE923 }
    else { $App.Root.Margin = New-Object System.Windows.Thickness 0; $App.El.BtnMax.Content = [string][char]0xE922 }
}

function Invoke-UiCaptionMin($App, $Control, $Info) { $App.Window.WindowState = "Minimized" }
function Invoke-UiCaptionMax($App, $Control, $Info) {
    if ($App.Window.WindowState -eq "Maximized") { $App.Window.WindowState = "Normal" } else { $App.Window.WindowState = "Maximized" }
}
function Invoke-UiCaptionClose($App, $Control, $Info) { $App.Window.Close() }

# ---------------------------------------------------------------- pages

function Get-PageNames {
    [ordered]@{
        Play = "NavPlay"
        Setup = "NavSetup"
        Saves = "NavSaves"
        Photos = "NavPhotos"
        Dlc = "NavDlc"
        Mods = "NavMods"
        PortWatch = "NavPortWatch"
        Game = "NavGame"
        GameFiles = "NavGameFiles"
        Tools = "NavTools"
        Logs = "NavLogs"
        ReleaseNotes = "NavReleaseNotes"
        Settings = "NavSettings"
    }
}

function Get-PageMotionTransforms($Page) {
    # Translate for page slides. Scale stays at 1 (kept so older TransformGroups still reset cleanly).
    $tx = $Page.RenderTransform
    if ($tx -is [System.Windows.Media.TransformGroup] -and -not $tx.IsFrozen -and $tx.Children.Count -ge 2) {
        $scale = $tx.Children[0]
        $move = $tx.Children[1]
        if ($scale -is [System.Windows.Media.ScaleTransform] -and $move -is [System.Windows.Media.TranslateTransform]) {
            return @{ Group = $tx; Scale = $scale; Translate = $move }
        }
    }
    if ($tx -is [System.Windows.Media.TranslateTransform] -and -not $tx.IsFrozen) {
        return @{ Group = $null; Scale = $null; Translate = $tx }
    }
    $move = New-Object System.Windows.Media.TranslateTransform
    $Page.RenderTransform = $move
    @{ Group = $null; Scale = $null; Translate = $move }
}

function Reset-PageVisual($Page, [double]$Opacity = 1.0) {
    $op = [System.Windows.UIElement]::OpacityProperty
    Stop-UiAnimation $Page $op $Opacity
    $Page.IsHitTestVisible = $true
    $Page.RenderTransformOrigin = New-Object System.Windows.Point 0.5, 0.5
    [System.Windows.Controls.Panel]::SetZIndex($Page, 0)
    $t = Get-PageMotionTransforms $Page
    if ($null -ne $t.Scale) {
        Stop-UiAnimation $t.Scale ([System.Windows.Media.ScaleTransform]::ScaleXProperty) 1
        Stop-UiAnimation $t.Scale ([System.Windows.Media.ScaleTransform]::ScaleYProperty) 1
    }
    Stop-UiAnimation $t.Translate ([System.Windows.Media.TranslateTransform]::XProperty) 0
    Stop-UiAnimation $t.Translate ([System.Windows.Media.TranslateTransform]::YProperty) 0
}

function Sync-PageNav($App, [string]$Name) {
    # Check the nav radio for $Name without re-entering Show-Page.
    $pages = Get-PageNames
    if (-not $pages.Contains($Name)) { return }
    $nav = $App.El[$pages[$Name]]
    if ($null -eq $nav -or $nav.IsChecked) { return }
    $App.PageNavSync = $true
    try { $nav.IsChecked = $true } finally { $App.PageNavSync = $false }
}

function Clear-PageBusy($App) {
    $App.PageBusy = $false
    $App.PageBusySince = $null
    $App.PagePending = ""
    $App.PageFadeOut = $null
}

function Invoke-UiPageEntered($App, $Control, $Info) {
    $job = $App.PageFadeOut
    if ($null -eq $job) { Clear-PageBusy $App; return }
    if ([string]$job.Token -ne [string]$App.PageFadeToken) { return }
    Clear-PageBusy $App
}

function Get-PageLoadSteps([string]$Name) {
    # (Mods ends with mods-catalog: the catalog is fetched while the user is still on Installed.)
    # What a page fills in after it is on screen, one small step per dispatcher turn.
    switch ($Name) {
        "Play" { @("play") }
        "Setup" { @("setup") }
        "Saves" { @("saves-view", "saves-backup", "saves-tab", "saves-slots", "saves-lists", "saves-misc") }
        "Photos" { @("photos") }
        "Dlc" { @("dlc") }
        "Mods" { @("mods-banner", "mods-view", "mods-ini", "mods-sync", "mods-catalog") }
        "PortWatch" { @("portwatch") }
        "Game" { @("game-index", "game-ui", "game-ini", "game-reload", "game-rows", "game-visible", "game-vram", "game-display") }
        "GameFiles" { @("gamefiles") }
        "Tools" { @("tools-view", "tools-runtime", "tools-bench") }
        "Logs" { @("logs") }
        "ReleaseNotes" { @("rel-start", "rel-cards", "rel-load") }
        "Settings" { @("settings-view", "settings-scan") }
        default { @() }
    }
}

function Invoke-PageLoadStep($App, [string]$Name, [string]$Step) {
    # Runs one step. Returns $true when the same step has more to do (rows built in batches).
    $live = -not ([bool]$App.Headless -or $null -eq $App.Root)
    $st = $App.PageLoadState
    switch ($Step) {
        "play" { Update-SegmentPill $App "Console"; Update-PlaytimeUi $App }
        "setup" { Start-UiPcSetupLoad $App }
        "saves-view" { if ($live) { Update-SavesView $App -Part Paths } else { Update-SavesView $App } }
        "saves-backup" { if ($live) { Update-SavesView $App -Part Backup } }
        "saves-tab" {
            $tab = if ($App.ContainsKey("SavesSubTab") -and [string]$App["SavesSubTab"] -ne "") { [string]$App["SavesSubTab"] } else { "Backups" }
            if ($live) { Show-SavesSubTab $App $tab -Part Tab } else { Show-SavesSubTab $App $tab }
        }
        "saves-slots" { if ($live) { Update-SaveManagerUi $App -Part Slots } }
        "saves-lists" { if ($live) { Update-SaveManagerUi $App -Part Lists } }
        "saves-misc" { if ($live) { Update-SaveManagerUi $App -Part Misc } }
        "photos" { Start-UiPhotosLoad $App }
        "dlc" { Update-DlcView $App }
        "mods-banner" {
            $sub = if ($App.ContainsKey("ModsSubTab") -and [string]$App["ModsSubTab"] -ne "") { [string]$App["ModsSubTab"] } else { "Installed" }
            if ($live) {
                Start-UiModsPageLoad $App
                Show-ModsSubTab $App $sub -SkipSync -Part Banner
            } else {
                Update-ModsView $App
                Show-ModsSubTab $App $sub
            }
        }
        "mods-view" {
            # Rows, the update check, and the file sync all stay off the UI thread.
            if ($live) {
                Show-ModsSubTab $App "Installed" -SkipSync -Part View
                Start-UiModsUpdateCheck $App
            }
        }
        "mods-ini" {
            $sub = if ($App.ContainsKey("ModsSubTab") -and [string]$App["ModsSubTab"] -ne "") { [string]$App["ModsSubTab"] } else { "Installed" }
            if ($live -and $sub -eq "Installed") { Show-ModsSubTab $App $sub -Part Ini }
        }
        "mods-sync" { if ($live) { Start-UiModsSync $App } }
        "mods-catalog" { if ($live) { Start-UiModsCatalogLoad $App -Prefetch } }
        "portwatch" { Update-PortwatchPage $App; Start-UiPortwatchLoad $App }
        "game-index" {
            try { Sync-AppCatalog $App } catch { }
            if ($App.GameF1Built) {
                $have = [int]$App.GameF1RowCount
                $want = @(Get-GameSettingRows).Count
                if ($want -ne $have) {
                    $App.GameF1Built = $false
                    $App.GameF1Controls = @{}
                    $App.GameF1RowCount = 0
                    $App.GameF1RowsByPage = @{}
                    $App.GameF1PagesBuilt = @{}
                }
            }
        }
        "game-ui" {
            Ensure-GameSettingsUi $App -DeferRows
            if ($App.El.ContainsKey("GameSettingsPath")) {
                $App.El.GameSettingsPath.Text = "Settings changed here override the in-game F10 menu on your next launch."
            }
        }
        "game-ini" {
            $App.IniValues = @{}
            try { $App.IniValues = Read-GameSettingsIni (Get-GameSettingsIniPath $App.Folders) } catch { }
            $st["Base"] = Get-RecommendedTable $App.Settings
            $st["Reload"] = @($App.GameF1Controls.Keys)
            $st["ReloadAt"] = 0
        }
        "game-reload" {
            # Rows built on an earlier visit pick up values changed elsewhere, a few per turn.
            $keys = @($st["Reload"])
            $i = [int]$st["ReloadAt"]
            if ($i -ge $keys.Count) { return $false }
            $last = [Math]::Min($i + 11, $keys.Count - 1)
            $chunk = [string[]]@($keys[$i..$last])
            $prev = [bool]$App.Loading
            $App.Loading = $true
            try { Load-GameSettingEntries $App $chunk $st["Base"] } finally { $App.Loading = $prev }
            $st["ReloadAt"] = $last + 1
            return ([int]$st["ReloadAt"] -lt $keys.Count)
        }
        "game-rows" {
            $pg = [string]$App.GameF1Page
            $new = @(Ensure-GameSettingsPageRows $App $pg 4)
            if ($new.Count -gt 0) {
                $prev = [bool]$App.Loading
                $App.Loading = $true
                try { Load-GameSettingEntries $App ([string[]]$new) $st["Base"] } finally { $App.Loading = $prev }
            }
            return [bool](Test-GameSettingsPageRowsLeft $App $pg)
        }
        "game-visible" {
            Set-GameF1PageVisible $App $App.GameF1Page
        }
        "game-vram" {
            try { Update-VramFitUi $App } catch { }
            try { Update-ProfilesUi $App } catch { }
            if ($App.El.ContainsKey("GameSettingsStatus")) { $App.El.GameSettingsStatus.Text = "Takes effect on the next launch." }
        }
        "game-display" {
            if ($live) { Update-DisplayHdrUi $App -Cached } else { Update-DisplayHdrUi $App }
            Update-SegmentPill $App "GamePage"
            Update-VisibleGameSettingPills $App
        }
        "gamefiles" {
            Set-CheckView $App
            if (-not [bool]$App.Headless -and $null -eq $App.CheckResult -and $null -eq $App.CheckJob -and $null -ne $App.Reference) {
                $gDir = [string]$App.Folders.GameDir
                if ($gDir -ne "" -and [IO.File]::Exists((Get-RebarPaths $App.Folders).GameExe)) {
                    [void](Start-UiGameCheck $App)
                }
            }
        }
        "tools-view" { Update-ToolsView $App }
        "tools-runtime" { if ($live) { Update-RuntimeSdkStatus $App -Cached } else { Update-RuntimeSdkStatus $App } }
        "tools-bench" { Update-SegmentPill $App "Profile"; Update-BenchmarkUi $App }
        "logs" { Update-LogsView $App; Update-LiveTelemetry $App }
        "rel-start" {
            if ($live) { Start-ReleaseNotesPageFill $App } else { Update-ReleaseNotesPage $App }
        }
        "rel-cards" {
            if (-not $live) { return $false }
            return [bool](Add-ReleaseNotesPageSlice $App)
        }
        "rel-load" { Start-UiReleaseNotesLoad $App }
        "settings-view" { Set-SettingsView $App }
        "settings-scan" { Start-UiStorageScan $App }
    }
    return $false
}

function Invoke-PageDataLoad($App, [string]$Name) {
    # Every step of a page in one go (headless renders, tests and callers that need it filled now).
    $App.PageLoadState = @{}
    try {
        foreach ($step in @(Get-PageLoadSteps $Name)) {
            $guard = 0
            while ([bool](Invoke-PageLoadStep $App $Name $step) -and $guard -lt 400) { $guard++ }
        }
    } catch {
        Show-RebarError $_
    }
}

function Start-UiPageLoad($App, [string]$Name, [int]$DelayMs = 0) {
    # Fills a visible page a step at a time, below input priority, so a click or another page
    # always wins and the page shows its content as each piece arrives.
    $App.PageLoadName = $Name
    $App.PageLoadSteps = @(Get-PageLoadSteps $Name)
    $App.PageLoadIndex = 0
    $App.PageLoadState = @{}
    $App.PageLoadBusy = ($App.PageLoadSteps.Count -gt 0)
    if ($null -ne $App.PageLoadTimer) { try { $App.PageLoadTimer.Stop() } catch { } }
    if (-not [bool]$App.PageLoadBusy) { return }
    if ($DelayMs -gt 0) {
        # Let the slide-in finish before the first step touches the page.
        if ($null -eq $App.PageLoadTimer) {
            $App.PageLoadTimer = New-Object System.Windows.Threading.DispatcherTimer
            Add-UiHandler $App.PageLoadTimer "Tick" "Invoke-UiPageLoadTimer"
        }
        $App.PageLoadTimer.Interval = [TimeSpan]::FromMilliseconds($DelayMs)
        $App.PageLoadTimer.Start()
        return
    }
    Request-UiPageLoadPump $App
}

function Invoke-UiPageLoadTimer($App, $Control, $Info) {
    if ($null -ne $App.PageLoadTimer) { $App.PageLoadTimer.Stop() }
    Request-UiPageLoadPump $App
}

function Request-UiPageLoadPump($App) {
    if ([bool]$App.PageLoadScheduled -or $null -eq $App.Root) { return }
    $App.PageLoadScheduled = $true
    $App.Root.Dispatcher.BeginInvoke([Action]{
        $a = Get-RebarApp
        if ($null -eq $a) { return }
        Invoke-UiPageLoadPump $a
    }, [System.Windows.Threading.DispatcherPriority]::Background) | Out-Null
}

function Invoke-UiPageLoadPump($App) {
    $App.PageLoadScheduled = $false
    if (-not [bool]$App.PageLoadBusy) { return }
    $name = [string]$App.PageLoadName
    if ($name -eq "" -or [string]$App.Page -ne $name) { $App.PageLoadBusy = $false; return }
    # The dusk intro owns the first frames; Complete-IntroFollowUp resumes the load.
    if (Test-UiIntroRunning $App) { return }
    $steps = @($App.PageLoadSteps)
    $i = [int]$App.PageLoadIndex
    if ($i -ge $steps.Count) { Complete-UiPageLoad $App; return }
    $again = $false
    try { $again = [bool](Invoke-PageLoadStep $App $name ([string]$steps[$i])) }
    catch { try { Show-RebarError $_ } catch { } }
    # A newer page may have started while this step ran.
    if ([string]$App.PageLoadName -ne $name -or -not [bool]$App.PageLoadBusy) { return }
    if (-not $again) { $App.PageLoadIndex = $i + 1 }
    if ([int]$App.PageLoadIndex -ge $steps.Count) { Complete-UiPageLoad $App; return }
    Request-UiPageLoadPump $App
}

function Complete-UiPageLoad($App) {
    $name = [string]$App.PageLoadName
    $App.PageLoadBusy = $false
    if ($App.Animate -and $name -ne "" -and $App.El.ContainsKey("Page$name")) {
        # Gradient flows for the controls this page just built.
        try { Start-UiTreeGradientFlows $App.El["Page$name"] 9000 } catch { }
    }
}

function Complete-PageLoad($App, [string]$Name) {
    # Render the target page FIRST so switching pages is always instant, then load page data.
    $pages = Get-PageNames
    if (-not $pages.Contains($Name)) { Clear-PageBusy $App; return }
    if ([string]$App.PagePending -ne $Name -and [string]$App.Page -ne $Name) {
        # A newer request replaced this one.
        return
    }

    if ($App.El.ContainsKey("PlayBgLayer")) {
        $App.El.PlayBgLayer.Visibility = "Collapsed"
    }

    $oldName = [string]$App.Page
    $App.Page = $Name
    Sync-PageNav $App $Name

    $order = @($pages.Keys)
    $from = if ($oldName -ne "" -and $pages.Contains($oldName)) { [array]::IndexOf($order, $oldName) } else { -1 }
    $to = [array]::IndexOf($order, $Name)
    $slide = 20.0
    if ($from -ge 0 -and $to -lt $from) { $slide = -$slide }

    foreach ($p in $pages.Keys) {
        if ($p -eq $Name) { continue }
        $el = $App.El["Page$p"]
        Reset-PageVisual $el 1
        $el.Visibility = "Collapsed"
    }

    $page = $App.El["Page$Name"]
    $fade = $App.Animate -and $oldName -ne "" -and -not $App.Headless
    if ($fade) { Reset-PageVisual $page 0 } else { Reset-PageVisual $page 1 }
    $page.Visibility = "Visible"
    $page.IsHitTestVisible = $true
    [System.Windows.Controls.Panel]::SetZIndex($page, 0)

    if ([bool]$App.Headless -or $null -eq $App.Root) {
        Invoke-PageDataLoad $App $Name
    } else {
        # The page is already visible. Its content arrives a step at a time below input priority,
        # after the slide-in when there is one, so the transition stays smooth.
        Start-UiPageLoad $App $Name $(if ($fade) { 190 } else { 0 })
    }

    if (-not $fade) {
        Clear-PageBusy $App
        Start-UiAmbientMotion $App
        return
    }

    $token = [guid]::NewGuid().ToString("N")
    $App.PageFadeToken = $token
    $op = [System.Windows.UIElement]::OpacityProperty
    $xProp = [System.Windows.Media.TranslateTransform]::XProperty
    $t = Get-PageMotionTransforms $page

    $fadeIn = New-Object System.Windows.Media.Animation.DoubleAnimation
    $fadeIn.From = 0
    $fadeIn.To = 1
    $fadeIn.Duration = New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds(160))
    $ease = New-Object System.Windows.Media.Animation.CubicEase
    $ease.EasingMode = "EaseOut"
    $fadeIn.EasingFunction = $ease
    Add-UiHandler $fadeIn "Completed" "Invoke-UiPageEntered"

    $slideIn = New-Object System.Windows.Media.Animation.DoubleAnimation
    $slideIn.From = $slide
    $slideIn.To = 0
    $slideIn.Duration = New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds(160))
    $slideIn.EasingFunction = $ease

    $App.PageFadeOut = @{ Token = $token; Fade = $fadeIn; Slide = $slideIn; Page = $Name }

    # Next render tick: start motion so the first painted frame is opacity 0, then it runs.
    $App.Root.Dispatcher.BeginInvoke([Action]{
        $a = Get-RebarApp
        if ($null -eq $a) { return }
        $job = $a.PageFadeOut
        if ($null -eq $job) { Clear-PageBusy $a; return }
        if ([string]$job.Token -ne [string]$a.PageFadeToken) { return }
        $el = $a.El["Page$($job.Page)"]
        if ($null -eq $el) { Clear-PageBusy $a; return }
        $tr = Get-PageMotionTransforms $el
        $el.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $job.Fade)
        $tr.Translate.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $job.Slide)
        Start-UiAmbientMotion $a
    }, [System.Windows.Threading.DispatcherPriority]::Render) | Out-Null
}

function Show-Page($App, [string]$Name) {
    # Nav highlight first (returns so WPF can paint), then load the page and animate in.
    # While PageBusy, further nav clicks are ignored and snapped back.
    $pages = Get-PageNames
    if (-not $pages.Contains($Name)) { return }
    if ([string]$App.Page -eq $Name -and -not $App.PageBusy) { return }

    if ($App.PageBusy) {
        # Safety: if a prior animation or callback stalled for >2s, clear PageBusy so nav never locks up.
        if ($null -ne $App.PageBusySince -and ([DateTime]::UtcNow - $App.PageBusySince).TotalSeconds -gt 2.0) {
            Clear-PageBusy $App
        } else {
            # Already loading this page, or block switching mid-load.
            if ([string]$App.PagePending -eq $Name) { Sync-PageNav $App $Name; return }
            Sync-PageNav $App $(if ([string]$App.PagePending -ne "") { [string]$App.PagePending } else { [string]$App.Page })
            return
        }
    }

    $App.PageBusy = $true
    $App.PageBusySince = [DateTime]::UtcNow
    $App.PagePending = $Name
    Sync-PageNav $App $Name

    # Headless / no dispatcher pump: load inline so tests see the page immediately.
    if ($App.Headless -or $null -eq $App.Root) {
        try { Complete-PageLoad $App $Name } catch { Clear-PageBusy $App; Show-RebarError $_ }
        return
    }

    # Yield so the Checked radio paints, then show the page before anything else queued
    # (Loaded runs ahead of the Background work that fills pages and finishes startup).
    $App.Root.Dispatcher.BeginInvoke([Action]{
        $a = Get-RebarApp
        if ($null -eq $a) { return }
        $pending = [string]$a.PagePending
        if ($pending -eq "") { Clear-PageBusy $a; return }
        try { Complete-PageLoad $a $pending } catch { Clear-PageBusy $a; Show-RebarError $_ }
    }, [System.Windows.Threading.DispatcherPriority]::Loaded) | Out-Null
}

function Invoke-UiNavChecked($App, $Control, $Info) {
    if ($App.PageNavSync) { return }
    $pages = Get-PageNames
    foreach ($p in $pages.Keys) {
        if ($pages[$p] -eq $Control.Name) { Show-Page $App $p; return }
    }
}

function Invoke-UiGoSettings($App, $Control, $Info) { Show-Page $App "Settings" }

# ---------------------------------------------------------------- credits

function Set-CreditsView($App) {
    # The first credit from credits.md, or the strip collapsed when the file has none.
    $App.CreditIndex = 0
    if (-not $App.El.ContainsKey("CreditsStrip")) { return }
    if (@($App.Credits).Count -eq 0) { $App.El.CreditsStrip.Visibility = "Collapsed"; return }
    Show-Credit $App 0
    $App.El.CreditsStrip.Visibility = "Visible"
}

function Show-Credit($App, [int]$Index) {
    $credit = @($App.Credits)[$Index]
    $App.CreditIndex = $Index
    $App.El.CreditQuote.Text = '"' + $credit.Quote + '"'
    $App.El.CreditName.Text = " - " + $credit.Name
    $App.El.CreditsStrip.ToolTip = Format-CreditLine $credit
}

function Start-CreditRotation($App) {
    # One credit stays put; two or more take turns.
    if ($null -ne $App.CreditTimer -and @($App.Credits).Count -gt 1) { $App.CreditTimer.Start() }
}

function Invoke-UiCreditTick($App, $Control, $Info) { Step-Credit $App }

function Step-Credit($App) {
    # The next credit, after the last the first again: the line fades out, and the fade-out's end
    # (Invoke-UiCreditFadedOut) swaps it and fades it back in. Without animations it swaps at once.
    $count = @($App.Credits).Count
    if ($count -lt 2) { return }
    $App.CreditNext = ($App.CreditIndex + 1) % $count
    if (-not $App.Animate) { Show-Credit $App $App.CreditNext; return }
    $fade = New-Object System.Windows.Media.Animation.DoubleAnimation
    $fade.To = 0
    $fade.Duration = New-Object System.Windows.Duration ([TimeSpan]::FromMilliseconds(300))
    Add-UiHandler $fade "Completed" "Invoke-UiCreditFadedOut"
    $App.El.CreditText.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $fade)
}

function Invoke-UiCreditFadedOut($App, $Control, $Info) {
    Show-Credit $App $App.CreditNext
    Set-UiAnimation -Target $App.El.CreditText -Property ([System.Windows.UIElement]::OpacityProperty) -From 0 -To 1 -Ms 300
}

# ---------------------------------------------------------------- Play: builds and containment

function Update-BuildList($App, [string]$Select = "") {
    # Lists builds\<name>\rebar.exe, <SourceDir>\target\{diag,release}\rebar.exe, and the free
    # Exe path, selects one and starts hashing whatever is not hashed yet (off the UI thread).
    $paths = Get-RebarPaths $App.Folders
    $dot = Get-Dot
    $builds = @(Get-RebarBuilds $paths.BuildsDir ([string]$App.Settings.Exe) ([string]$App.Folders.SourceDir))
    $items = @($builds | ForEach-Object {
            $where = "builds\"
            if (-not $_.Listed) { $where = "Other folder" }
            [pscustomobject]@{ Name = $_.Name; Exe = $_.Exe; Listed = $_.Listed; Detail = ("{0:yyyy-MM-dd HH:mm}  {1}  {2}  {1}  {3}" -f $_.Date, $dot, (Format-Bytes $_.Size), $where) }
        })
    $App.Builds = $items
    if ($Select -eq "") { $Select = [string]$App.Settings.Exe }
    $pick = $null
    foreach ($i in $items) { if ([string]::Equals($i.Exe, $Select, [StringComparison]::OrdinalIgnoreCase)) { $pick = $i } }
    if ($null -eq $pick -and $items.Count -gt 0) {
        $default = Get-DefaultBuild $builds
        foreach ($i in $items) { if ($i.Exe -eq $default.Exe) { $pick = $i } }
    }
    $App.Loading = $true
    try {
        $App.El.BuildPicker.ItemsSource = $items
        $App.El.BuildPicker.SelectedItem = $pick
    } finally { $App.Loading = $false }
    if ($items.Count -eq 0) { $App.El.BuildEmpty.Visibility = "Visible" } else { $App.El.BuildEmpty.Visibility = "Collapsed" }
    if ($null -ne $pick) { $App.Settings.Exe = $pick.Exe } else { $App.Settings.Exe = "" }
    Start-BuildHashing $App
    Update-Containment $App
    Sync-AppCatalog $App
}

function Start-BuildHashing($App) {
    $todo = @($App.Builds | Where-Object { (Get-CachedSha256 $_.Exe $App.HashCache) -eq "" } | ForEach-Object { $_.Exe })
    if ($todo.Count -eq 0) { return }
    if ($null -ne $App.HashJob) { $App.HashPending = $true; return }
    $App.HashJob = Start-FileHashJob $todo $App.HashCache
}

function Update-BuildDetails($App) {
    $exe = [string]$App.Settings.Exe
    $t = $App.El.BuildSha
    if ($exe -eq "") {
        $t.Text = "Select a build"
        $t.Foreground = Get-UiBrush $App "Muted"
        $t.ToolTip = "Compile a build in Build and Tools, or browse to one, and set your game folder."
        return
    }
    $sha = Get-CachedSha256 $exe $App.HashCache
    $dot = Get-Dot
    $dpi = "high-DPI fix added at launch"
    if ($null -ne $App.Containment -and $App.Containment.Dpi) { $dpi = "high-DPI fix on" }
    if ($sha -eq "") { $t.Text = "Checking this build" }
    else { $t.Text = "Build ready" }
    $t.Foreground = Get-UiBrush $App $(if ($sha -eq "") { "Muted" } else { "Ok" })
    $t.ToolTip = "$exe`nSHA-256 $sha`n$dpi"
}

function Update-Containment($App) {
    $exe = [string]$App.Settings.Exe
    $App.Containment = $null
    if ($exe -ne "" -and [IO.File]::Exists($exe)) { $App.Containment = Get-ContainmentState $exe }
    Set-ContainmentView $App
}

function Set-ContainmentView($App) {
    $e = $App.El
    $c = $App.Containment
    if ($null -eq $c) {
        $e.ContainDot.Fill = Get-UiBrush $App "Dim"
        $e.ContainText.Text = "No build selected"
        $e.ContainPill.Background = Get-UiBrush $App "Surface2"
        $e.ContainPill.BorderBrush = Get-UiBrush $App "Line"
        $e.ContainBlock.IsEnabled = $false
        $e.ContainBlock.Visibility = "Visible"
    } elseif ((Get-ContainmentError $c) -ne "") {
        $e.ContainDot.Fill = Get-UiBrush $App "Bad"
        $e.ContainText.Text = "Containment check failed: $(Get-ContainmentError $c)"
        $e.ContainPill.Background = Get-UiBrush $App "BadSoft"
        $e.ContainPill.BorderBrush = Get-UiBrush $App "Bad"
        $e.ContainBlock.IsEnabled = $true
        $e.ContainBlock.Visibility = "Visible"
    } elseif ($c.Contained) {
        $e.ContainDot.Fill = Get-UiBrush $App "Ok"
        $e.ContainText.Text = "Contained: blocked in and out, firewall on"
        $e.ContainPill.Background = Get-UiBrush $App "OkSoft"
        $e.ContainPill.BorderBrush = Get-UiBrush $App "Ok"
        $e.ContainBlock.Visibility = "Collapsed"
    } else {
        $e.ContainDot.Fill = Get-UiBrush $App "Bad"
        $missing = @(Get-ContainmentProblems $c)
        if (-not $c.BlockIn -and -not $c.BlockOut) { $e.ContainText.Text = "Not blocked: no firewall rules" }
        elseif (-not $c.BlockIn -or -not $c.BlockOut) { $e.ContainText.Text = "Not blocked: one rule missing" }
        else { $e.ContainText.Text = "Firewall is off" }
        $e.ContainPill.Background = Get-UiBrush $App "BadSoft"
        $e.ContainPill.BorderBrush = Get-UiBrush $App "Bad"
        $e.ContainBlock.IsEnabled = $true
        $e.ContainBlock.Visibility = "Visible"
    }
    $e.ContainPill.ToolTip = $e.ContainText.Text
    if ($null -ne $c -and -not $c.Contained) { $e.ContainPill.ToolTip = "Missing: " + ((Get-ContainmentProblems $c) -join ", ") }
    Update-BuildDetails $App
    Update-ReadyState $App
    Update-PreloadView $App
}

function Sync-AppCatalog($App) {
    # Re-reads larp's reference files (profiles, switch catalog) when one changed on disk and brings
    # every view that shows them along: profile list, Game page rows, Tools commands, hardware line,
    # command preview. The files are the launcher's only source of recommended flags.
    $ref = Get-Reference
    $changed = -not [object]::ReferenceEquals($ref, $App.ReferenceDoc)
    $App.ReferenceDoc = $ref
    if ($changed) {
        $App.GameF1Built = $false
        $App.GameF1Controls = @{}
        $App.GameF1RowCount = 0
        $App.GameF1RowsByPage = @{}
        $App.GameF1PagesBuilt = @{}
        if ($null -ne $App.El -and $App.El.ContainsKey("PresetPicker")) {
            $keep = $App.Loading
            $App.Loading = $true
            try {
                $App.El.PresetPicker.ItemsSource = @((Get-RebarPresets).Values | ForEach-Object { [string]$_.Label })
                $App.El.PresetPicker.SelectedItem = (Get-PresetLabel ([string]$App.Settings.Preset))
            } finally { $App.Loading = $keep }
        }
    }
    Update-ToolsConsole $App
    Update-HwProbe $App
    Update-ArgvPreview $App
}

function Update-HwProbe($App) {
    if (-not $App.El.ContainsKey("HwProbe")) { return }
    try {
        $facts = Get-HardwareFacts
        $hw = Get-HwProbeText ([string]$App.Settings.Exe)
        $ref = Get-Reference
        $id = Get-RecommendedProfile $ref $facts ([string]$App.Settings.Preset)
        if ($id -ne "") { $App.El.HwProbe.Text = "$hw  $(Get-Dot)  $((Get-ReferenceProfile $ref $id).Label)" }
        else { $App.El.HwProbe.Text = $hw }
    }
    catch { $App.El.HwProbe.Text = "Hardware check failed" }
}

function Update-ArgvPreview($App) {
    if (-not $App.El.ContainsKey("ArgvPreview")) { return }
    try {
        Read-PlayView $App
        $argv = Get-GameArguments $App.Settings $App.Folders
        $App.El.ArgvPreview.Text = "Launch command ready"
        $App.El.ArgvPreview.ToolTip = $argv
        $App.El.ArgvPreview.Foreground = Get-UiBrush $App "Ok"
    } catch {
        $App.El.ArgvPreview.Text = "Launch command unavailable"
        $App.El.ArgvPreview.ToolTip = "Launch command unavailable"
        $App.El.ArgvPreview.Foreground = Get-UiBrush $App "Muted"
    }
}
function Invoke-UiBuildPicked($App, $Control, $Info) {
    if ($App.Loading) { return }
    $item = $App.El.BuildPicker.SelectedItem
    if ($null -eq $item) { return }
    $App.Settings.Exe = $item.Exe
    Save-AppSettings $App
    Set-LaunchProblems $App @()
    Update-Containment $App
    Sync-AppCatalog $App
    Update-RuntimeSdkStatus $App
    Set-Status $App "Build: $(Get-RebarFriendlyName ([string]$item.Name))" "info"
}

function Set-SelectedBuildExe($App, [string]$ExePath) {
    $App.Settings.Exe = $ExePath
    $inferred = Find-SourceDirFromExe $ExePath
    if ($inferred -ne "" -and -not [string]::Equals([string]$App.Folders.SourceDir, $inferred, [StringComparison]::OrdinalIgnoreCase)) {
        $folders = [ordered]@{}
        foreach ($k in Get-FolderKeys) { $folders[$k] = $App.Folders[$k] }
        $folders.SourceDir = $inferred
        Set-AppFolders $App $folders
        Update-BuildList $App $ExePath
        Save-AppSettings $App
        return
    }
    Update-BuildList $App $ExePath
    Save-AppSettings $App
}

function Invoke-UiBuildBrowse($App, $Control, $Info) {
    if ($App.Headless) { return }
    $pick = New-Object Microsoft.Win32.OpenFileDialog
    $pick.Title = "Pick a runtime build exe"
    $pick.Filter = "Runtime exe (rebar.exe)|rebar.exe|Executables (*.exe)|*.exe"
    $pick.CheckFileExists = $true
    $current = [string]$App.Settings.Exe
    if ($current -ne "" -and [IO.File]::Exists($current)) { $pick.InitialDirectory = [IO.Path]::GetDirectoryName($current) }
    if ($pick.ShowDialog($App.Window) -ne $true) { return }
    if (-not (Test-FullFolderPath $pick.FileName)) {
        [void](Show-RebarDialog -Title "Not a drive path" -Kind "warn" -Message "Pick an exe on a drive letter (like C:\...). Network paths are not used for builds.")
        return
    }
    if ([string]::Equals([IO.Path]::GetFileName($pick.FileName), (Get-GameExeName), [StringComparison]::OrdinalIgnoreCase)) {
        [void](Show-RebarDialog -Title "That is the game" -Kind "warn" -Message "That file is the game itself. Choose it as the game folder instead, and pick a Rebar build here.")
        return
    }
    Set-SelectedBuildExe $App $pick.FileName
}

function Invoke-UiBuildRefresh($App, $Control, $Info) {
    Update-BuildList $App
    Set-Status $App "Found $(@($App.Builds).Count) build(s)." "info"
}

function Get-ContainmentText($State) {
    # What a containment check found, in a sentence or two, for the Check and Block dialogs.
    if ($null -eq $State) { return "No build is selected, so there is nothing to check." }
    $err = Get-ContainmentError $State
    if ($err -ne "") { return "The firewall could not be read: $err`r`n`r`nThe Windows Firewall service may be stopped. Until it can be read, Launch stays refused." }
    if ($State.Contained) { return "This build is cut off from the network: Windows Firewall blocks it inbound and outbound, and the firewall is on." }
    $missing = @(Get-ContainmentProblems $State)
    "This build is not cut off from the network yet. Missing: $($missing -join ', ').`r`n`r`nPress Block (admin) to add the firewall rules."
}

function Invoke-UiContainCheck($App, $Control, $Info) {
    # The Check button: reads the firewall again and says what it found.
    Update-Containment $App
    $c = $App.Containment
    $ok = $null -ne $c -and [bool]$c.Contained
    if ($ok) { Set-Status $App "This build is cut off from the network." "ok" }
    else { Set-Status $App "This build is not cut off from the network yet." "warn" }
    $title = if ($ok) { "Contained" } elseif ($null -eq $c) { "No build selected" } elseif ((Get-ContainmentError $c) -ne "") { "Containment check failed" } else { "Not contained" }
    [void](Show-RebarDialog -Title $title -Kind $(if ($ok) { "info" } else { "warn" }) -Buttons @("OK") -Message (Get-ContainmentText $c))
}

function Get-ContainmentBlockCommand([string]$Script, [string]$Exe, [string]$Log) {
    # What the elevated, hidden PowerShell runs: Set-RebarContainment.ps1 in a child process whose
    # output (and its refusals, written to stderr) go to $Log and $Log.err, then its exit code.
    $q = { param($v) "'" + ($v -replace "'", "''") + "'" }
    $argv = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$Script`" -Exe `"$Exe`""
    @(
        "`$p = Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -Wait -PassThru -ArgumentList $(& $q $argv) -RedirectStandardOutput $(& $q $Log) -RedirectStandardError $(& $q ($Log + '.err'))"
        "exit `$p.ExitCode"
    ) -join "; "
}

function Invoke-UiContainBlock($App, $Control, $Info) {
    # Set-RebarContainment.ps1 needs administrator rights: Windows asks, then it runs hidden, its
    # output in <home>\logs\containment.log. A dialog says it started; the poll tick
    # (Complete-ContainmentBlock) checks again and says how it ended.
    $exe = [string]$App.Settings.Exe
    if ($exe -eq "" -or -not [IO.File]::Exists($exe)) {
        [void](Show-RebarDialog -Title "No build selected" -Kind "warn" -Buttons @("OK") -Message "Pick a build on Play first. The firewall rules are for that build.")
        return
    }
    $script = [IO.Path]::Combine($App.AppRoot, "Set-RebarContainment.ps1")
    if (-not [IO.File]::Exists($script)) { [void](Show-RebarDialog -Title "Missing script" -Kind "error" -Message "Set-RebarContainment.ps1 is not next to Rebar.ps1 ($script)."); return }
    if ($null -ne $App.Elevated -and -not $App.Elevated.HasExited) {
        [void](Show-RebarDialog -Title "Already blocking" -Kind "info" -Buttons @("OK") -Message "The launcher is still adding the firewall rules for this build. It tells you when that is done.")
        return
    }
    $logDir = [IO.Path]::Combine((Get-RebarHomeDir), "logs")
    $log = [IO.Path]::Combine($logDir, "containment.log")
    $command = Get-ContainmentBlockCommand $script $exe $log
    $App.ContainmentCommand = $command
    $App.ContainmentLog = $log
    if ($App.Headless) { $App.Opened.Add("elevated: $exe"); return }
    [void][IO.Directory]::CreateDirectory($logDir)
    foreach ($f in @($log, ($log + ".err"))) { if ([IO.File]::Exists($f)) { try { [IO.File]::Delete($f) } catch { } } }
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    try {
        $p = Start-Process -FilePath "powershell.exe" -Verb RunAs -WindowStyle Hidden -PassThru `
            -ArgumentList ("-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand " + $encoded)
        [void]$p.Handle                                                         # keeps the exit code readable
    } catch {
        Set-Status $App "The firewall rules were not added: the administrator prompt was declined." "warn"
        [void](Show-RebarDialog -Title "Not blocked" -Kind "warn" -Buttons @("OK") `
            -Message "Windows' administrator prompt was declined or failed, so no firewall rules were added. Adding them needs administrator rights: press Block (admin) again and choose Yes.`r`n`r`n$($_.Exception.Message)")
        return
    }
    $App.Elevated = $p
    Set-Status $App "Adding the firewall rules for this build..." "info"
    [void](Show-RebarDialog -Title "Blocking the network" -Kind "info" -Buttons @("OK") `
        -Message "The launcher is adding two Windows Firewall rules that block this build inbound and outbound.`r`n`r`nIt takes a few seconds. You can keep using the launcher; it checks the firewall again and tells you when it is done.")
}

function Complete-ContainmentBlock($App) {
    # Poll tick: the elevated script ended. Reads the firewall again and says how it went, with the
    # end of its output when it failed.
    if ($null -eq $App.Elevated -or -not $App.Elevated.HasExited) { return }
    $p = $App.Elevated
    $App.Elevated = $null
    $code = -1
    try { $code = [int]$p.ExitCode } catch { }
    $log = [string]$App.ContainmentLog
    $tail = ""
    foreach ($f in @($log, ($log + ".err"))) {
        if ($f -ne "" -and [IO.File]::Exists($f)) { $tail += ((@(Get-Content -LiteralPath $f -ErrorAction SilentlyContinue) | Select-Object -Last 25) -join "`r`n") + "`r`n" }
    }
    Update-Containment $App
    $c = $App.Containment
    if ($null -ne $c -and $c.Contained) {
        Set-Status $App "This build is cut off from the network." "ok"
        [void](Show-RebarDialog -Title "Blocked" -Kind "info" -Buttons @("OK") -Message ("The firewall rules are in place. " + (Get-ContainmentText $c) + "`r`n`r`nThe launcher has checked again; Play is up to date."))
        return
    }
    $why = if ($code -eq 0) { "The rules were added, but the build is still not contained." } else { "Set-RebarContainment.ps1 ended with exit code $code." }
    Set-Status $App "Blocking the network failed (exit $code)." "bad"
    [void](Show-RebarDialog -Title "Not blocked" -Kind "error" -Buttons @("OK") `
        -Message "$why $(Get-ContainmentText $c)`r`n`r`nIts output: $log" -Details $tail.Trim())
}

# ---------------------------------------------------------------- Play: game settings

function Set-PlayView($App) {
    $s = $App.Settings
    $e = $App.El
    $App.Loading = $true
    try {
        Update-PlayFolderBoxes $App
        if ($s.Console -eq "series-s") { $e.ConsoleS.IsChecked = $true }
        elseif ($s.Console -eq "ps5-pro" -and $e.ContainsKey("ConsolePro")) { $e.ConsolePro.IsChecked = $true }
        else { $e.ConsoleX.IsChecked = $true }
        if ($e.ContainsKey("PlayerPicker")) {
            $player = if ($s.Contains("Player")) { [string]$s.Player } else { "1" }
            $playerIdx = [array]::IndexOf(@(Get-Players), $player)
            if ($playerIdx -lt 0) { $playerIdx = 0 }
            $e.PlayerPicker.SelectedIndex = $playerIdx
        }
        if ($e.ContainsKey("ContainmentBypass")) {
            $e.ContainmentBypass.IsChecked = [bool]($s.Contains("ContainmentBypass") -and $s.ContainmentBypass)
        }
        if ($e.ContainsKey("ShowPanel")) { $e.ShowPanel.IsChecked = [bool]($s.Contains("ShowPanel") -and $s.ShowPanel) }
        if ($e.ContainsKey("FpsOverlay")) { $e.FpsOverlay.IsChecked = [bool]($s.Contains("FpsOverlay") -and $s.FpsOverlay) }
        if ($e.ContainsKey("AutoOpenLog")) { $e.AutoOpenLog.IsChecked = [bool]($s.Contains("AutoOpenLog") -and $s.AutoOpenLog) }
        if ($e.ContainsKey("ShowIntro")) { $e.ShowIntro.IsChecked = [bool](-not $s.Contains("ShowIntro") -or $s.ShowIntro) }
        if ($e.ContainsKey("ShowIntroMusic")) { $e.ShowIntroMusic.IsChecked = [bool](-not $s.Contains("ShowIntroMusic") -or $s.ShowIntroMusic) }
        if ($e.ContainsKey("SkipToIIS")) { $e.SkipToIIS.IsChecked = [bool](-not $s.Contains("SkipToIIS") -or $s.SkipToIIS) }
        if ($e.ContainsKey("GpuCrashDiagnostics")) { $e.GpuCrashDiagnostics.IsChecked = [bool]($s.Contains("GpuCrashDiagnostics") -and $s.GpuCrashDiagnostics) }
        if ($e.ContainsKey("AutoMinimize")) { $e.AutoMinimize.IsChecked = [bool](-not $s.Contains("AutoMinimize") -or $s.AutoMinimize) }
        $e.PresetPicker.SelectedItem = (Get-PresetLabel ([string]$s.Preset))
        if ($e.ContainsKey("PlayKeepLogs")) { $e.PlayKeepLogs.IsChecked = [bool]$s.KeepLogs }
        $e.AdvancedLogging.IsChecked = [bool]$s.AdvancedLogging
        $e.LogLevel.SelectedItem = [string]$s.LogLevel
        $e.SaveChoice.SelectedIndex = [array]::IndexOf($App.SaveKeys, [string]$s.SaveChoice)
    } finally { $App.Loading = $false }
    Update-PlayDerived $App
    Update-SegmentPill $App "Console"
}
function Update-PlayFolderBoxes($App) {
    $e = $App.El
    if ($e.ContainsKey("PlayFolder_GameDir")) { Set-UiFolderBox $App $e.PlayFolder_GameDir ([string]$App.Folders.GameDir) }
    if ($e.ContainsKey("PlayFolder_SourceDir")) { Set-UiFolderBox $App $e.PlayFolder_SourceDir ([string]$App.Folders.SourceDir) }
}

# ---------------------------------------------------------------- Game Settings: full F1 (rebar-settings.txt)

function Get-GameSettingPillMaxOptions {
    # Side-by-side Segment pills when the choice list is short; ComboBox past this.
    8
}

function New-GameSettingOptionLabels($Values) {
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($v in @($Values)) {
        $stored = [string](Get-CatalogProp $v "value" "")
        $shown = [string](Get-CatalogProp $v "label" $stored)
        if ($shown -eq "" -and $stored -eq "") { $shown = "Default / unset" }
        elseif ($shown -eq "") { $shown = $stored }
        $out.Add([pscustomobject]@{ Value = $stored; Label = $shown; Tip = [string](Get-CatalogProp $v "tip" "") })
    }
    $out.ToArray()
}

function Resolve-GameSettingChoice($Row, [string]$Value) {
    # The choice a stored value is on a Game Settings row: its own value, or the choice that lists
    # it among its aliases (case ignored: "true" is On, "4k" is 2160p). $null when none matches.
    if ($null -eq $Row) { return $null }
    foreach ($v in @(Get-CatalogProp $Row "values" @())) {
        $own = [string](Get-CatalogProp $v "value" "")
        if ($own -eq "") { continue }
        if ($own -ieq $Value) { return $own }
        foreach ($a in @(Get-CatalogProp $v "aliases" @())) { if ([string]$a -ieq $Value) { return $own } }
    }
    $null
}

function Get-GameSettingChoiceLabel($Row, [string]$Value) {
    $own = Resolve-GameSettingChoice $Row $Value
    foreach ($v in @(Get-CatalogProp $Row "values" @())) { if ([string](Get-CatalogProp $v "value" "") -ceq [string]$own -and $null -ne $own) { return [string](Get-CatalogProp $v "label" $own) } }
    $Value
}

function Get-GameSettingSameAsDefault($Entry, $Base, [string]$Key) {
    # The choice that is what the first one (unset) gives: the profile's recommendation, else the
    # switch's own default. Hidden on the row, so one meaning is not shown twice. "" when none.
    if ($null -eq $Entry -or -not $Entry.Contains("Row")) { return "" }
    if ($null -ne $Base -and $Base.Contains($Key) -and [string]$Base[$Key] -ne "") {
        $own = Resolve-GameSettingChoice $Entry.Row ([string]$Base[$Key])
        if ($null -ne $own) { return [string]$own }
        return ""
    }
    [string](Get-CatalogProp $Entry.Row "defaultValue" "")
}

function Set-GameSettingHidden($Entry, [string]$Value) {
    # Collapses the choice $Value (the first choice already gives it); shows every other.
    if ($null -eq $Entry) { return }
    $items = if ([string]$Entry.Mode -eq "segment" -and $null -ne $Entry.SegmentButtons) { @($Entry.SegmentButtons.Children) } elseif ($null -ne $Entry.Combo) { @($Entry.Combo.Items) } else { @() }
    foreach ($i in $items) {
        if ($i -isnot [System.Windows.UIElement]) { continue }
        $tag = [string]$i.Tag
        $i.Visibility = if ($tag -ne "" -and $tag -ceq $Value) { "Collapsed" } else { "Visible" }
    }
}

function Set-GameSettingDefaultLabel($Entry, [string]$Text) {
    # The first choice (unset) names what it gives: "Recommended: 4x", "Default: off", or a value
    # set elsewhere that is none of the choices ("Set in the switch list: 0.33").
    if ($null -eq $Entry) { return }
    if ([string]$Entry.Mode -eq "segment" -and $null -ne $Entry.SegmentButtons) {
        foreach ($child in @($Entry.SegmentButtons.Children)) { if ($child -is [System.Windows.Controls.RadioButton] -and [string]$child.Tag -eq "") { $child.Content = $Text; break } }
    } elseif ($null -ne $Entry.Combo) {
        foreach ($item in @($Entry.Combo.Items)) { if ($item -is [System.Windows.Controls.ComboBoxItem] -and [string]$item.Tag -eq "") { $item.Content = $Text; break } }
    }
}

function Build-GameSettingRowControl($App, $Row, $SegStyle, $TrackStyle, $PillStyle, [int]$PillMax) {
    $key = [string](Get-CatalogProp $Row "key" "")
    $page = [string](Get-CatalogProp $Row "page" "")
    $labelKey = [string](Get-CatalogProp $Row "label" $key)
    $vals = @(Get-CatalogProp $Row "values" @())
    $live = [bool](Get-CatalogProp $Row "live" $false)
    $isIni = [string](Get-CatalogProp $Row "store" "switch") -eq "ini"
    $shownKey = if ($isIni) { [string](Get-CatalogProp $Row "iniKey" $key) } else { $key }
    $unsetTip = if ($isIni) { "$shownKey = default: the game's own value" } else { "$key unset: the profile's value, else the switch's default" }
    $options = @(New-GameSettingOptionLabels $vals)
    $usePills = ($options.Count -gt 0) -and ($options.Count -le $PillMax)

    $grid = New-Object System.Windows.Controls.Grid
    $grid.Margin = New-Object System.Windows.Thickness 0, 0, 0, 12
    $grid.Tag = $page
    [void]$grid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition))
    [void]$grid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition))
    $colLabel = New-Object System.Windows.Controls.ColumnDefinition
    $colLabel.Width = New-Object System.Windows.GridLength 220
    $colField = New-Object System.Windows.Controls.ColumnDefinition
    $colField.Width = New-Object System.Windows.GridLength 1, ([System.Windows.GridUnitType]::Star)
    [void]$grid.ColumnDefinitions.Add($colLabel)
    [void]$grid.ColumnDefinitions.Add($colField)

    $name = New-Object System.Windows.Controls.TextBlock
    $name.Text = $labelKey
    $name.FontSize = 12.5
    $name.FontWeight = [System.Windows.FontWeights]::SemiBold
    $name.VerticalAlignment = "Center"
    $name.TextWrapping = "Wrap"
    $about = [string](Get-CatalogProp $Row "about" "")
    $tech = [string](Get-CatalogProp $Row "tech" "")
    $tip = "$shownKey"
    if ($tech -ne "") { $tip += "`n" + $tech }
    if ($live) { $tip += " (live in-game)" }
    $name.ToolTip = $tip
    [System.Windows.Controls.Grid]::SetColumn($name, 0)
    [void]$grid.Children.Add($name)
    if ($about -ne "") {
        $help = New-Object System.Windows.Controls.TextBlock
        $help.Text = $about
        $help.FontSize = 11.5
        $help.Opacity = 0.72
        $help.TextWrapping = "Wrap"
        $help.Margin = New-Object System.Windows.Thickness 0, 4, 0, 0
        $help.MaxWidth = 760
        $help.HorizontalAlignment = "Left"
        [System.Windows.Controls.Grid]::SetRow($help, 1)
        [System.Windows.Controls.Grid]::SetColumn($help, 1)
        [void]$grid.Children.Add($help)
    }

    $entry = @{
        Grid = $grid; Page = $page; Row = $Row; Key = $key; Held = ""; Topic = [string](Get-CatalogProp $Row "topic" "")
        Mode = ""; Combo = $null; SegmentHost = $null; SegmentPill = $null; SegmentButtons = $null
    }

    if ($usePills) {
        $track = New-Object System.Windows.Controls.Border
        if ($null -ne $TrackStyle) { $track.Style = $TrackStyle }
        $track.Padding = New-Object System.Windows.Thickness 2
        $track.MinHeight = 34
        $track.HorizontalAlignment = "Left"
        $track.VerticalAlignment = "Center"

        $segHost = New-Object System.Windows.Controls.Grid
        $pill = New-Object System.Windows.Controls.Border
        if ($null -ne $PillStyle) { $pill.Style = $PillStyle }
        $pill.Width = 1
        $pill.RenderTransform = New-Object System.Windows.Media.TranslateTransform 0, 0
        $segButtons = New-Object System.Windows.Controls.StackPanel
        $segButtons.Orientation = "Horizontal"
        $group = "GameF1_$key"
        $optFirst = $true
        foreach ($opt in $options) {
            $rb = New-Object System.Windows.Controls.RadioButton
            if ($null -ne $SegStyle) { $rb.Style = $SegStyle }
            $rb.GroupName = $group
            $rb.Content = $opt.Label
            $rb.Tag = $opt.Value
            $rb.FontSize = 12
            $rb.Padding = New-Object System.Windows.Thickness 8, 5, 8, 5
            $rb.ToolTip = if ($opt.Value -eq "") { $unsetTip } elseif ([string]$opt.Tip -ne "") { "$($opt.Tip)`n$shownKey=$($opt.Value)" } else { "$shownKey=$($opt.Value)" }
            if ($optFirst) { $rb.IsChecked = $true; $optFirst = $false }
            Add-UiHandler $rb "Checked" "Invoke-UiGameSettingSegmentChecked"
            [void]$segButtons.Children.Add($rb)
        }
        [void]$segHost.Children.Add($pill)
        [void]$segHost.Children.Add($segButtons)
        $track.Child = $segHost
        Add-UiHandler $segHost "SizeChanged" "Invoke-UiGameSettingSegmentSized"
        $segHost.Tag = $key
        [System.Windows.Controls.Grid]::SetColumn($track, 1)
        [void]$grid.Children.Add($track)
        $entry.Mode = "segment"
        $entry.SegmentHost = $segHost
        $entry.SegmentPill = $pill
        $entry.SegmentButtons = $segButtons
    } else {
        $combo = New-Object System.Windows.Controls.ComboBox
        $combo.MinHeight = 36
        $combo.Height = 36
        $combo.FontSize = 12
        $combo.VerticalAlignment = "Center"
        $combo.HorizontalAlignment = "Left"
        $combo.MinWidth = 180
        $combo.Tag = $key
        $combo.ToolTip = $shownKey
        foreach ($opt in $options) {
            $item = New-Object System.Windows.Controls.ComboBoxItem
            $item.Content = $opt.Label
            $item.Tag = $opt.Value
            $item.ToolTip = if ($opt.Value -eq "") { $unsetTip } elseif ([string]$opt.Tip -ne "") { "$($opt.Tip)`n$shownKey=$($opt.Value)" } else { "$shownKey=$($opt.Value)" }
            [void]$combo.Items.Add($item)
        }
        if ($combo.Items.Count -gt 0) { $combo.SelectedIndex = 0 }
        Add-UiHandler $combo "SelectionChanged" "Invoke-UiGameSettingChanged"
        [System.Windows.Controls.Grid]::SetColumn($combo, 1)
        [void]$grid.Children.Add($combo)
        $entry.Mode = "combo"
        $entry.Combo = $combo
    }
    $entry
}

function Ensure-GameSettingsPageRows($App, [string]$Page, [int]$Limit = 0) {
    # Lazily build the WPF controls for a single Game Settings section so opening Game Settings is instant.
    # Limit > 0 builds only that many new rows and leaves the section unfinished when more remain.
    if ([string]$Page -eq "") { return @() }
    if ($null -eq $App.GameF1PagesBuilt) { $App.GameF1PagesBuilt = @{} }
    if ($App.GameF1PagesBuilt.ContainsKey($Page) -and [bool]$App.GameF1PagesBuilt[$Page]) { return @() }
    if ($null -eq $App.GameF1RowsByPage -or -not $App.GameF1RowsByPage.ContainsKey($Page)) {
        $App.GameF1PagesBuilt[$Page] = $true
        return @()
    }
    if (-not $App.El.ContainsKey("GameSettingsRows")) { return @() }
    $hostPanel = $App.El.GameSettingsRows
    $segStyle = $App.Root.TryFindResource("Segment")
    $trackStyle = $App.Root.TryFindResource("SegmentTrack")
    $pillStyle = $App.Root.TryFindResource("SegmentPill")
    $pillMax = Get-GameSettingPillMaxOptions

    $added = New-Object System.Collections.Generic.List[string]
    $prevLoading = [bool]$App.Loading
    $App.Loading = $true
    $more = $false
    try {
        $pageRows = $App.GameF1RowsByPage[$Page]
        foreach ($r in $pageRows) {
            $k = [string](Get-CatalogProp $r "key" "")
            if ($k -eq "" -or $App.GameF1Controls.ContainsKey($k)) { continue }
            if ($Limit -gt 0 -and $added.Count -ge $Limit) { $more = $true; break }
            $entry = Build-GameSettingRowControl $App $r $segStyle $trackStyle $pillStyle $pillMax
            [void]$hostPanel.Children.Add($entry.Grid)
            $App.GameF1Controls[$k] = $entry
            [void]$added.Add($k)
        }
        if (-not $more) { $App.GameF1PagesBuilt[$Page] = $true }
    } finally {
        $App.Loading = $prevLoading
    }
    $added.ToArray()
}

function Test-GameSettingsPageRowsLeft($App, [string]$Page) {
    if ($null -eq $App.GameF1PagesBuilt) { return $true }
    if ($App.GameF1PagesBuilt.ContainsKey($Page) -and [bool]$App.GameF1PagesBuilt[$Page]) { return $false }
    if ($null -eq $App.GameF1RowsByPage -or -not $App.GameF1RowsByPage.ContainsKey($Page)) { return $false }
    foreach ($r in $App.GameF1RowsByPage[$Page]) {
        $k = [string](Get-CatalogProp $r "key" "")
        if ($k -ne "" -and -not $App.GameF1Controls.ContainsKey($k)) { return $true }
    }
    $false
}

function Ensure-GameSettingsUi($App, [switch]$AllPages, [switch]$DeferRows) {
    # F1 page chips + cached row index. Interactive mode builds only the active section on demand
    # (15-20 rows instead of all 312 at once) so Game Settings opens immediately.
    # -DeferRows builds the chips and the row index, and leaves the section rows for later slices.
    if ($App.GameF1Built) {
        if ($AllPages -or [bool]$App.Headless) {
            foreach ($pg in @($App.GameF1RowsByPage.Keys)) { [void](Ensure-GameSettingsPageRows $App ([string]$pg)) }
        }
        return
    }
    if (-not $App.El.ContainsKey("GamePageSegmentButtons") -or -not $App.El.ContainsKey("GameSettingsRows")) { return }

    $prevLoading = [bool]$App.Loading
    $App.Loading = $true
    try {
        $buttons = $App.El.GamePageSegmentButtons
        $buttons.Children.Clear()
        $validPages = @(Get-GamePageOrder)
        if ([string]$App.GameF1Page -eq "" -or $validPages -notcontains [string]$App.GameF1Page) {
            $App.GameF1Page = [string]($validPages | Select-Object -First 1)
        }
        foreach ($page in $validPages) {
            $rb = New-Object System.Windows.Controls.RadioButton
            $rb.Style = $App.Root.TryFindResource("Segment")
            $rb.GroupName = "GameF1Page"
            $rb.Content = Get-GamePageTitle $page
            $rb.Tag = $page
            $rb.FontSize = 12
            $rb.Padding = New-Object System.Windows.Thickness 8, 5, 8, 5
            $rb.ToolTip = "Section: $(Get-GamePageTitle $page)"
            if ($page -eq [string]$App.GameF1Page) { $rb.IsChecked = $true }
            Add-UiHandler $rb "Checked" "Invoke-UiGameF1PageChecked"
            [void]$buttons.Children.Add($rb)
        }
        $hostPanel = $App.El.GameSettingsRows
        $hostPanel.Children.Clear()
        $App.GameF1Controls = @{}
        $App.GameF1PagesBuilt = @{}
        $App.GameF1RowsByPage = @{}

        $rows = @(Get-GameSettingRows)
        $App.GameF1RowCount = $rows.Count
        if ($rows.Count -eq 0 -and $App.El.ContainsKey("GameSettingsEmpty")) {
            $App.El.GameSettingsEmpty.Visibility = "Visible"
        } elseif ($App.El.ContainsKey("GameSettingsEmpty")) {
            $App.El.GameSettingsEmpty.Visibility = "Collapsed"
        }

        foreach ($r in $rows) {
            $pg = [string](Get-CatalogProp $r "page" "")
            if (-not $App.GameF1RowsByPage.ContainsKey($pg)) {
                $App.GameF1RowsByPage[$pg] = New-Object System.Collections.Generic.List[object]
            }
            [void]$App.GameF1RowsByPage[$pg].Add($r)
        }

        if ($AllPages -or [bool]$App.Headless) {
            foreach ($pg in $validPages) { [void](Ensure-GameSettingsPageRows $App $pg) }
            foreach ($pg in @($App.GameF1RowsByPage.Keys)) { [void](Ensure-GameSettingsPageRows $App ([string]$pg)) }
        } elseif (-not $DeferRows) {
            [void](Ensure-GameSettingsPageRows $App ([string]$App.GameF1Page))
        }

        $App.GameF1Built = $true
    } finally {
        $App.Loading = $prevLoading
    }
}

function Get-GameF1PageTopics($App, [string]$Page) {
    # The topics the rows of $Page carry, in Get-GameTopics order (none for most pages).
    $used = @{}
    if ($null -ne $App.GameF1RowsByPage -and $App.GameF1RowsByPage.ContainsKey($Page)) {
        $pageRows = $App.GameF1RowsByPage[$Page]
        foreach ($r in $pageRows) {
            $tp = [string](Get-CatalogProp $r "topic" "")
            if ($tp -ne "") { $used[$tp] = $true }
        }
    } else {
        foreach ($c in @($App.GameF1Controls.Values)) {
            if ([string]$c.Page -eq $Page -and [string]$c.Topic -ne "") { $used[[string]$c.Topic] = $true }
        }
    }
    @(@((Get-GameTopics).Keys) | Where-Object { $used.ContainsKey([string]$_) })
}

function Update-GameTopicBar($App, [string]$Page, [string[]]$Topics) {
    # Shows the second row of chips for a page split into topics, rebuilt when the page changes.
    $e = $App.El
    if (-not ($e.ContainsKey("GameTopicFit") -and $e.ContainsKey("GameTopicSegmentButtons"))) { return }
    if ($Topics.Count -eq 0) { $e.GameTopicFit.Visibility = "Collapsed"; return }
    $e.GameTopicFit.Visibility = "Visible"
    if ([string]$App.GameF1TopicPage -eq $Page -and @($e.GameTopicSegmentButtons.Children).Count -eq $Topics.Count) {
        foreach ($child in @($e.GameTopicSegmentButtons.Children)) {
            if ([string]$child.Tag -eq [string]$App.GameF1Topic -and -not $child.IsChecked) { $child.IsChecked = $true }
        }
        return
    }
    $prevLoading = [bool]$App.Loading
    $App.Loading = $true
    try {
        $buttons = $e.GameTopicSegmentButtons
        $buttons.Children.Clear()
        $titles = Get-GameTopics
        foreach ($t in $Topics) {
            $rb = New-Object System.Windows.Controls.RadioButton
            $rb.Style = $App.Root.TryFindResource("Segment")
            $rb.GroupName = "GameF1Topic"
            $rb.Content = [string]$titles[$t]
            $rb.Tag = $t
            $rb.FontSize = 11.5
            $rb.Padding = New-Object System.Windows.Thickness 8, 4, 8, 4
            $rb.ToolTip = "Topic: $([string]$titles[$t])"
            if ($t -eq [string]$App.GameF1Topic) { $rb.IsChecked = $true }
            Add-UiHandler $rb "Checked" "Invoke-UiGameF1TopicChecked"
            [void]$buttons.Children.Add($rb)
        }
        $App.GameF1TopicPage = $Page
    } finally { $App.Loading = $prevLoading }
}

function Invoke-UiGameF1TopicChecked($App, $Control, $Info) {
    if ($App.Loading) { return }
    $topic = [string]$Control.Tag
    if ($topic -eq "") { return }
    $App.GameF1Topic = $topic
    # The page keeps its scroll position when a topic chip is picked.
    Set-GameF1PageVisible $App ([string]$App.GameF1Page) -AnimateTopicPill
}

function Set-GameF1PageVisible($App, [string]$Page, [switch]$AnimatePill, [switch]$AnimateTopicPill) {
    # Show rows for $Page (and, on a page split into topics, for its chosen topic only).
    # Lazily builds this section's WPF controls the first time it is visited.
    $App.GameF1Page = $Page
    $newKeys = @(Ensure-GameSettingsPageRows $App $Page)
    if ($newKeys.Count -gt 0) {
        $prevLoad = [bool]$App.Loading
        $App.Loading = $true
        try { Load-GameSettingEntries $App $newKeys (Get-RecommendedTable $App.Settings) }
        finally { $App.Loading = $prevLoad }
    }
    $topics = @(Get-GameF1PageTopics $App $Page)
    if ($topics.Count -gt 0 -and $topics -notcontains [string]$App.GameF1Topic) { $App.GameF1Topic = [string]$topics[0] }
    foreach ($key in @($App.GameF1Controls.Keys)) {
        $c = $App.GameF1Controls[$key]
        $shown = [string]$c.Page -eq $Page -and ($topics.Count -eq 0 -or [string]$c.Topic -eq [string]$App.GameF1Topic)
        $c.Grid.Visibility = $(if ($shown) { "Visible" } else { "Collapsed" })
    }
    Update-GameTopicBar $App $Page $topics
    $isHeap = $Page -eq (Get-ShaderHeapPageKey)
    if ($App.El.ContainsKey("GamePageLede")) {
        $blurb = Get-GamePageBlurb $Page
        if ($blurb -eq "") { $blurb = Get-GamePageTitle $Page }
        $App.El.GamePageLede.Text = $blurb
    }
    # The Shaders category shows the NVIDIA shader heap panel and the replacements folder above its switches.
    if ($App.El.ContainsKey("ShaderHeapPanel")) { $App.El.ShaderHeapPanel.Visibility = $(if ($isHeap) { "Visible" } else { "Collapsed" }) }
    if ($isHeap) { Update-ShaderHeapPanel $App }
    if ($App.El.ContainsKey("ShaderReplacePanel")) { $App.El.ShaderReplacePanel.Visibility = $(if ($isHeap) { "Visible" } else { "Collapsed" }) }
    if ($isHeap) { Update-ShaderReplacePanel $App }
    # Upscaling shows DLSS 5 Neural Rendering, Ray Reconstruction, INT8, and Intel XeSS quick-download panel.
    $isUp = $Page -eq (Get-UpscalingAddonsPageKey)
    if ($App.El.ContainsKey("UpscalingAddonsPanel")) { $App.El.UpscalingAddonsPanel.Visibility = $(if ($isUp) { "Visible" } else { "Collapsed" }) }
        if ($isUp) { try { Update-UpscalingAddonsPanel $App } catch { } }
    try { Update-NeuralRenderingRows $App } catch { }
    # Frame gen shows its add-ons (MFG Unlocker, Streamline, Reflex 2 Frame Warp, XeSS FG, OptiScaler) above its switches.
    $isFg = $Page -eq (Get-FrameGenAddonsPageKey)
    if ($App.El.ContainsKey("FrameGenAddonsPanel")) { $App.El.FrameGenAddonsPanel.Visibility = $(if ($isFg) { "Visible" } else { "Collapsed" }) }
    if ($isFg) { try { Update-FrameGenAddonsPanel $App } catch { } }
    if ($App.El.ContainsKey("GamePageSegmentButtons")) {
        foreach ($child in @($App.El.GamePageSegmentButtons.Children)) {
            if ($child -is [System.Windows.Controls.RadioButton] -and [string]$child.Tag -eq $Page) {
                if (-not $child.IsChecked) { $child.IsChecked = $true }
                break
            }
        }
    }
    if ($AnimatePill) { Update-SegmentPill $App "GamePage" -Animate }
    else { Update-SegmentPill $App "GamePage" }
    if ($topics.Count -gt 0) {
        if ($AnimateTopicPill) { Update-SegmentPill $App "GameTopic" -Animate }
        else { Update-SegmentPill $App "GameTopic" }
    }
    Update-VisibleGameSettingPills $App
}

function Get-GameSettingValue($Entry) {
    # Stored REBAR_* value from a Game Settings row (segment Tag or ComboBoxItem.Tag). A value set
    # elsewhere that is none of the row's choices (Held) stays as it is until a choice is picked.
    if ($null -eq $Entry) { return "" }
    if ($Entry.Contains("Held") -and [string]$Entry.Held -ne "") {
        $picked = Get-GameSettingPicked $Entry
        if ($picked -eq "") { return [string]$Entry.Held }
        return $picked
    }
    Get-GameSettingPicked $Entry
}

function Get-GameSettingPicked($Entry) {
    if ($null -eq $Entry) { return "" }
    if ([string]$Entry.Mode -eq "segment" -and $null -ne $Entry.SegmentButtons) {
        foreach ($child in @($Entry.SegmentButtons.Children)) {
            if ($child -is [System.Windows.Controls.RadioButton] -and $child.IsChecked) {
                return [string]$child.Tag
            }
        }
        return ""
    }
    $combo = $Entry.Combo
    if ($null -eq $combo) { return "" }
    $item = $combo.SelectedItem
    if ($null -eq $item) { return "" }
    if ($item -is [System.Windows.Controls.ComboBoxItem]) { return [string]$item.Tag }
    if ($null -ne (Get-Member -InputObject $item -Name Value -ErrorAction SilentlyContinue)) {
        return [string]$item.Value
    }
    [string]$item
}

# Compat alias for older test helpers.
function Get-GameSettingComboValue($ComboOrEntry) {
    if ($null -eq $ComboOrEntry) { return "" }
    if ($ComboOrEntry -is [hashtable] -or $ComboOrEntry -is [System.Collections.IDictionary]) {
        return Get-GameSettingValue $ComboOrEntry
    }
    $item = $ComboOrEntry.SelectedItem
    if ($null -eq $item) { return "" }
    if ($item -is [System.Windows.Controls.ComboBoxItem]) { return [string]$item.Tag }
    [string]$item
}

function Set-GameSettingValue($Entry, [string]$Want) {
    # Shows a stored value: its choice (an alias picks the choice it means), or, for a value that is
    # none of them, the first choice with the value held (Get-GameSettingValue gives it back).
    if ($null -eq $Entry) { return }
    if ($Entry.Contains("Held")) { $Entry.Held = "" }
    if ($Want -ne "" -and $Entry.Contains("Row")) {
        $own = Resolve-GameSettingChoice $Entry.Row $Want
        if ($null -ne $own) { $Want = $own }
        elseif ($Entry.Contains("Held")) { $Entry.Held = $Want; $Want = "" }
    }
    if ([string]$Entry.Mode -eq "segment" -and $null -ne $Entry.SegmentButtons) {
        $matched = $false
        foreach ($child in @($Entry.SegmentButtons.Children)) {
            if ($child -isnot [System.Windows.Controls.RadioButton]) { continue }
            if ([string]$child.Tag -eq $Want) {
                if (-not $child.IsChecked) { $child.IsChecked = $true }
                $matched = $true
                break
            }
        }
        if (-not $matched) {
            foreach ($child in @($Entry.SegmentButtons.Children)) {
                if ($child -is [System.Windows.Controls.RadioButton]) {
                    $child.IsChecked = $true
                    break
                }
            }
        }
        return
    }
    $combo = $Entry.Combo
    if ($null -eq $combo) { return }
    $matched = $false
    foreach ($item in @($combo.Items)) {
        $stored = if ($item -is [System.Windows.Controls.ComboBoxItem]) { [string]$item.Tag } else { [string]$item.Value }
        if ($stored -eq $Want) { $combo.SelectedItem = $item; $matched = $true; break }
    }
    if (-not $matched -and $combo.Items.Count -gt 0) { $combo.SelectedIndex = 0 }
}

function Load-GameSettingEntries($App, [string[]]$Keys, $Base) {
    foreach ($key in @($Keys)) {
        if (-not $App.GameF1Controls.ContainsKey($key)) { continue }
        $entry = $App.GameF1Controls[$key]
        if ([string](Get-CatalogProp $entry.Row "store" "switch") -eq "ini") {
            # An in-game option: what settings.ini holds now ("" = default or no line).
            $iniKey = [string](Get-CatalogProp $entry.Row "iniKey" "")
            $now = if ($null -ne $App.IniValues -and $App.IniValues.ContainsKey($iniKey)) { [string]$App.IniValues[$iniKey] } else { "" }
            Set-GameSettingHidden $entry ""
            Set-GameSettingValue $entry $now
            $text = if ([string]$entry.Held -ne "") { "Saved value: $($entry.Held)" } else { "Default (the game's own)" }
            Set-GameSettingDefaultLabel $entry $text
            continue
        }
        $value = Get-SwitchValue $App.Settings $key
        $same = Get-GameSettingSameAsDefault $entry $Base $key
        if ($Base.Contains($key) -and $value -ceq [string]$Base[$key]) { $value = "" }   # the recommendation itself: shown on its own choice
        elseif ($same -ne "" -and $value -ne "" -and [string](Resolve-GameSettingChoice $entry.Row $value) -ceq $same) { $value = "" }
        Set-GameSettingHidden $entry $same
        Set-GameSettingValue $entry $value
        $text = if ([string]$entry.Held -ne "") { "Set in the switch list: $($entry.Held)" }
            elseif ($Base.Contains($key) -and [string]$Base[$key] -ne "") { "Recommended: " + (Get-GameSettingChoiceLabel $entry.Row ([string]$Base[$key])) }
            else { $d = [string](Get-CatalogProp $entry.Row "defaultText" ""); if ($d -ne "") { "Default: $d" } else { "Default" } }
        Set-GameSettingDefaultLabel $entry $text
    }
}

function Load-GameSettingsIntoUi($App) {
    Ensure-GameSettingsUi $App
    if ($App.El.ContainsKey("GameSettingsPath")) {
        $App.El.GameSettingsPath.Text = "Settings changed here override the in-game F10 menu on your next launch."
    }
    $App.Loading = $true
    try {
        $base = Get-RecommendedTable $App.Settings
        $App.IniValues = @{}
        try { $App.IniValues = Read-GameSettingsIni (Get-GameSettingsIniPath $App.Folders) } catch { }
        Load-GameSettingEntries $App @($App.GameF1Controls.Keys) $base
    } finally { $App.Loading = $false }
    Set-GameF1PageVisible $App $App.GameF1Page
    try { Update-VramFitUi $App } catch { }
    try { Update-ProfilesUi $App } catch { }
    if ($App.El.ContainsKey("GameSettingsStatus")) {
        $App.El.GameSettingsStatus.Text = "Takes effect on the next launch."
    }
}

function Read-GameSettingsFromUi($App) {
    # The rows whose choice differs from what the settings hold now (name -> value; "" = back to the profile).
    $changes = [ordered]@{}
    $base = Get-RecommendedTable $App.Settings
    foreach ($key in @($App.GameF1Controls.Keys)) {
        $entry = $App.GameF1Controls[$key]
        if ([string](Get-CatalogProp $entry.Row "store" "switch") -eq "ini") { continue }   # settings.ini rows: Read-IniSettingsFromUi
        $want = Get-GameSettingValue $entry
        $now = Get-SwitchValue $App.Settings $key
        $nowChoice = if ($now -ne "" -and $entry.Contains("Row")) { Resolve-GameSettingChoice $entry.Row $now } else { $null }
        if ($null -ne $nowChoice -and $nowChoice -ceq $want) { continue }   # "true" shown as On is not a change
        if ($want -eq "" -and $base.Contains($key) -and $now -ceq [string]$base[$key]) { continue }   # Recommended, and it is
        if ($want -eq "" -and $null -ne $nowChoice -and [string]$nowChoice -ceq (Get-GameSettingSameAsDefault $entry $base $key)) { continue }   # what the default gives
        if ($want -cne $now) { $changes[$key] = $want }
    }
    $changes
}

function Read-IniSettingsFromUi($App) {
    # The settings.ini rows whose choice differs from the file as it was loaded (option key -> value;
    # "" = back to default), and each key's section.
    $changes = [ordered]@{}
    $sections = @{}
    $held = if ($null -ne $App.IniValues) { $App.IniValues } else { @{} }
    foreach ($key in @($App.GameF1Controls.Keys)) {
        $entry = $App.GameF1Controls[$key]
        if ([string](Get-CatalogProp $entry.Row "store" "switch") -ne "ini") { continue }
        $iniKey = [string](Get-CatalogProp $entry.Row "iniKey" "")
        $want = Get-GameSettingValue $entry
        $now = if ($held.ContainsKey($iniKey)) { [string]$held[$iniKey] } else { "" }
        if ($want -cne $now) { $changes[$iniKey] = $want; $sections[$iniKey] = [string](Get-CatalogProp $entry.Row "section" "picture") }
    }
    [pscustomobject]@{ Changes = $changes; Sections = $sections }
}

function Save-UiIniSettings($App, $Ini) {
    # Writes the settings.ini rows' changes; asks first while the game runs (F10 writes the file too).
    # Returns the number of options written, or -1 when the user kept the file as it is.
    if (@($Ini.Changes.Keys).Count -eq 0) { return 0 }
    $running = @()
    try { $running = @(Get-RunningRuntimeProcesses) } catch { }
    if ($running.Count -gt 0) {
        $answer = Show-RebarDialog -Title "The game is running" -Kind "question" -Buttons @("Save anyway", "Cancel") `
            -Message "The game is running. Its F10 menu can overwrite these settings later. Most options also take effect only after the next launch. Save anyway?"
        if ($answer -ne "Save anyway") { return -1 }
    }
    $n = Save-GameSettingsIni (Get-GameSettingsIniPath $App.Folders) $Ini.Changes $Ini.Sections
    foreach ($k in @($Ini.Changes.Keys)) { $App.IniValues[$k] = [string]$Ini.Changes[$k] }
    $n
}
function Update-VisibleGameSettingPills($App, [switch]$Animate) {
    foreach ($key in @($App.GameF1Controls.Keys)) {
        $c = $App.GameF1Controls[$key]
        if ([string]$c.Mode -ne "segment") { continue }
        if ([string]$c.Page -ne [string]$App.GameF1Page) { continue }
        if ($Animate) { Update-SegmentPill $App ("GameSetting:" + $key) -Animate }
        else { Update-SegmentPill $App ("GameSetting:" + $key) }
    }
}

function Update-GameSettingsView($App) {
    # Refresh the rows when visiting Game (the reference files may have changed).
    try { Sync-AppCatalog $App } catch { }
    if ($App.GameF1Built) {
        $have = [int]$App.GameF1RowCount
        $want = @(Get-GameSettingRows).Count
        if ($want -ne $have) {
            $App.GameF1Built = $false
            $App.GameF1Controls = @{}
            $App.GameF1RowCount = 0
            $App.GameF1RowsByPage = @{}
            $App.GameF1PagesBuilt = @{}
        }
    }
    Load-GameSettingsIntoUi $App
}
function Invoke-UiGameF1PageChecked($App, $Control, $Info) {
    if ($App.Loading) { return }
    $page = [string]$Control.Tag
    if ($page -eq "") { return }
    Set-GameF1PageVisible $App $page -AnimatePill
}

function Invoke-GameSettingsRevert($App, [string]$Page) {
    # Back to the profile's recommendation for every row of the page ("" = every page).
    # A page of settings.ini rows puts its options back to default in the file instead; "every page"
    # (Reset all) is the switches only, so the in-game menu's file is changed only page by page.
    $n = 0
    # Reset all stays the switches only, so the in-game menu's file is changed only page by page.
    if ($Page -ne "") {
        $changes = [ordered]@{}; $sections = @{}
        $held = if ($null -ne $App.IniValues) { $App.IniValues } else { @{} }
        foreach ($r in @(Get-GameSettingRows)) {
            if ([string]$r.page -cne $Page) { continue }
            if ([string](Get-CatalogProp $r "store" "switch") -ne "ini") { continue }
            $k = [string]$r.iniKey
            if ($held.ContainsKey($k) -and [string]$held[$k] -ne "") { $changes[$k] = ""; $sections[$k] = [string]$r.section }
        }
        if ($changes.Count -gt 0) {
            $done = Save-UiIniSettings $App ([pscustomobject]@{ Changes = $changes; Sections = $sections })
            $n += [Math]::Max(0, $done)
        }
        if (Test-IniGamePage $Page) { return $n }
    }
    foreach ($r in @(Get-GameSettingRows)) {
        if ([string](Get-CatalogProp $r "store" "switch") -eq "ini") { continue }
        if ($Page -ne "" -and [string]$r.page -cne $Page) { continue }
        if ((Get-SwitchValue $App.Settings ([string]$r.key)) -cne "") { Set-SwitchValue $App.Settings ([string]$r.key) ""; $n++ }
    }
    $n
}

function Invoke-UiGameSettingsReset($App, $Control, $Info) {
    # Reset only the open section to the profile's recommendation.
    Ensure-GameSettingsUi $App
    $page = [string]$App.GameF1Page
    $title = Get-GamePageTitle $page
    $answer = Show-RebarDialog -Title "Reset $title" -Kind "question" -Buttons @("Reset section", "Cancel") `
        -Message "Reset the $title switches to the profile's recommendation? Other sections stay as they are."
    if ($answer -ne "Reset section") { return }
    [void](Invoke-GameSettingsRevert $App $page)
    Save-AppSettings $App
    Set-SwitchGrid $App
    Update-PlayDerived $App
    Load-GameSettingsIntoUi $App
    if ($App.El.ContainsKey("GameSettingsSave")) { Set-SaveButtonState $App $App.El.GameSettingsSave "ok" }
    if ($App.El.ContainsKey("GameSettingsStatus")) { $App.El.GameSettingsStatus.Text = "Reset $title to the profile." }
    Set-Status $App "$title reset to the profile's recommendation." "ok"
}

function Invoke-UiGameSettingsResetAll($App, $Control, $Info) {
    Ensure-GameSettingsUi $App
    $answer = Show-RebarDialog -Title "Reset all game settings" -Kind "question" -Buttons @("Reset all", "Cancel") `
        -Message "Put every switch on this page back to the profile's recommendation?"
    if ($answer -ne "Reset all") { return }
    [void](Invoke-GameSettingsRevert $App "")
    Save-AppSettings $App
    Set-SwitchGrid $App
    Update-PlayDerived $App
    Load-GameSettingsIntoUi $App
    if ($App.El.ContainsKey("GameSettingsSave")) { Set-SaveButtonState $App $App.El.GameSettingsSave "ok" }
    if ($App.El.ContainsKey("GameSettingsStatus")) { $App.El.GameSettingsStatus.Text = "Reset all sections to the profile." }
    Set-Status $App "All game switches reset to the profile's recommendation." "ok"
}
function Invoke-UiGameSettingChanged($App, $Control, $Info) {
    if ($App.Loading) { return }
    if ($null -ne $Control -and $Control -is [System.Windows.Controls.ComboBox] -and $App.GameF1Controls.ContainsKey([string]$Control.Tag)) { $App.GameF1Controls[[string]$Control.Tag].Held = "" }
    if ($App.El.ContainsKey("GameSettingsSave")) { Set-SaveButtonState $App $App.El.GameSettingsSave "idle" }
    if ($App.El.ContainsKey("GameSettingsStatus")) {
        $App.El.GameSettingsStatus.Text = "Unsaved changes."
    }
    try { Update-NeuralRenderingRows $App } catch { }
}

function Invoke-UiGameSettingSegmentChecked($App, $Control, $Info) {
    if ($App.Loading) { return }
    $key = ""
    if ($null -ne $Control.Parent -and $null -ne $Control.Parent.Parent) {
        $key = [string]$Control.Parent.Parent.Tag
    }
    if ($key -eq "" -and $null -ne $Control.GroupName -and $Control.GroupName.StartsWith("GameF1_")) {
        $key = $Control.GroupName.Substring(7)
    }
    if ($key -ne "") {
        if ($App.GameF1Controls.ContainsKey($key)) { $App.GameF1Controls[$key].Held = "" }
        Update-SegmentPill $App ("GameSetting:" + $key) -Animate
    }
    Invoke-UiGameSettingChanged $App $Control $Info
    try { Update-NeuralRenderingRows $App } catch { }
}

function Invoke-UiGameSettingSegmentSized($App, $Control, $Info) {
    $key = [string]$Control.Tag
    if ($key -eq "") { return }
    Update-SegmentPill $App ("GameSetting:" + $key) -Snap
}

function Invoke-UiGameSettingsSave($App, $Control, $Info) {
    Ensure-GameSettingsUi $App
    $changes = Read-GameSettingsFromUi $App
    $ini = Read-IniSettingsFromUi $App
    try {
        foreach ($key in @($changes.Keys)) { Set-SwitchValue $App.Settings $key ([string]$changes[$key]) }
        Save-AppSettings $App
        Set-SwitchGrid $App
        Update-PlayDerived $App
        $iniDone = Save-UiIniSettings $App $ini
        try { Update-VramFitUi $App } catch { }
        try { Update-ProfilesUi $App } catch { }
        $iniNote = if ($iniDone -lt 0) { " In-game settings were left as they are." } elseif (@($ini.Changes.Keys).Count -gt 0) { " $(@($ini.Changes.Keys).Count) in-game settings saved." } else { "" }
        if ($App.El.ContainsKey("GameSettingsSave")) { Set-SaveButtonState $App $App.El.GameSettingsSave $(if ($iniDone -lt 0) { "idle" } else { "ok" }) }
        if ($App.El.ContainsKey("GameSettingsStatus")) { $App.El.GameSettingsStatus.Text = "Saved ($(@($changes.Keys).Count + [Math]::Max(0, @($ini.Changes.Keys).Count * [int]($iniDone -ge 0))) changed).$iniNote" }
        Set-Status $App "Game settings saved.$iniNote" "ok"
    } catch {
        if ($App.El.ContainsKey("GameSettingsSave")) { Set-SaveButtonState $App $App.El.GameSettingsSave "error" }
        if ($App.El.ContainsKey("GameSettingsStatus")) { $App.El.GameSettingsStatus.Text = "Could not save." }
        Set-Status $App "Could not save game settings: $($_.Exception.Message)" "bad"
    }
}

function Invoke-UiGameSettingsReload($App, $Control, $Info) {
    Load-GameSettingsIntoUi $App
    if ($App.El.ContainsKey("GameSettingsSave")) { Set-SaveButtonState $App $App.El.GameSettingsSave "idle" }
    Set-Status $App "Game settings reloaded." "info"
}

function Invoke-UiGameSettingsOpenFile($App, $Control, $Info) {
    # The in-game menu's settings.ini (what the F10 menu wrote), when it exists.
    Open-UiTextFile $App (Get-GameSettingsIniPath $App.Folders)
}

function Update-VramFitUi($App) {
    $e = $App.El
    if (-not $e.ContainsKey("VramFitPanel")) { return }
    $facts = Get-AppOverride $App "HardwareFacts"
    if ($null -eq $facts) { $facts = Get-CachedHardwareFacts }
    $fit = Get-VramFit $App.Settings $App.IniValues $facts
    $verdictLabel = switch ([string]$fit.Verdict) {
        "fits"  { "Fits comfortably" }
        "tight" { "Tight fit" }
        "over"  { "Over budget" }
        default { "GPU VRAM unknown" }
    }
    if ($fit.VramGb -gt 0) {
        $e.VramFitSummary.Text = ("VRAM Fit: {0:N1} / {1:N1} GB usable ({2:N0} GB GPU) - {3}" -f $fit.TotalGb, $fit.UsableGb, $fit.VramGb, $verdictLabel)
        $e.VramFitBar.Value = [Math]::Min(100, [Math]::Round($fit.Ratio * 100.0, 0))
    } else {
        $e.VramFitSummary.Text = ("VRAM Fit: ~{0:N1} GB estimated ({1})" -f $fit.TotalGb, $verdictLabel)
        $e.VramFitBar.Value = 0
    }
    $barBrush = switch ([string]$fit.Verdict) {
        "fits"  { Get-UiBrush $App "Ok" }
        "tight" { Get-UiBrush $App "Gold" }
        "over"  { Get-UiBrush $App "Bad" }
        default { Get-UiBrush $App "Muted" }
    }
    if ($null -ne $barBrush) { $e.VramFitBar.Foreground = $barBrush }
    $parts = @($fit.Segments | ForEach-Object { "{0}: {1:N2} GB" -f $_.Label, $_.Gb })
    $dot = Get-Dot
    $e.VramFitBreakdown.Text = ($parts -join "  $dot  ")
    if (@($fit.Advisories).Count -gt 0) {
        $e.VramFitAdvisory.Text = ($fit.Advisories -join " ")
        $e.VramFitAdvisory.Visibility = "Visible"
    } else {
        $e.VramFitAdvisory.Text = ""
        $e.VramFitAdvisory.Visibility = "Collapsed"
    }
    $e.VramFitTrim.Visibility = if ($fit.CanTrim) { "Visible" } else { "Collapsed" }
    $e.VramFitUndo.Visibility = if ($null -ne $App.VramTrimUndo) { "Visible" } else { "Collapsed" }
}

function Invoke-UiVramFitTrim($App, $Control, $Info) {
    $facts = Get-AppOverride $App "HardwareFacts"
    if ($null -eq $facts) { $facts = Get-CachedHardwareFacts }
    $plan = Get-VramTrimPlan $App.Settings $App.IniValues $facts
    if (-not $plan.Changed) {
        Set-Status $App "Settings already fit comfortably in VRAM." "ok"
        Update-VramFitUi $App
        return
    }
    $undo = Invoke-VramTrim $App.Settings $App.IniValues $plan
    $App.VramTrimUndo = $undo
    Save-AppSettings $App
    if (@($undo.AppliedIni.Keys).Count -gt 0) {
        $sections = @{}
        foreach ($k in @($undo.AppliedIni.Keys)) { $sections[$k] = "picture" }
        try {
            [void](Save-GameSettingsIni (Get-GameSettingsIniPath $App.Folders) $undo.AppliedIni $sections)
            foreach ($k in @($undo.AppliedIni.Keys)) { $App.IniValues[$k] = [string]$undo.AppliedIni[$k] }
        } catch { }
    }
    Set-SwitchGrid $App
    Update-PlayDerived $App
    Load-GameSettingsIntoUi $App
    Set-Status $App ("Trimmed VRAM ({0:N1} -> {1:N1} GB): {2}" -f $plan.Before.TotalGb, $plan.After.TotalGb, ($plan.Steps -join "; ")) "ok"
}

function Invoke-UiVramFitUndo($App, $Control, $Info) {
    if ($null -eq $App.VramTrimUndo) { return }
    $iniBack = Undo-VramTrim $App.Settings $App.VramTrimUndo
    $App.VramTrimUndo = $null
    Save-AppSettings $App
    if ($null -ne $iniBack -and @($iniBack.Keys).Count -gt 0) {
        $sections = @{}
        foreach ($k in @($iniBack.Keys)) { $sections[$k] = "picture" }
        try {
            [void](Save-GameSettingsIni (Get-GameSettingsIniPath $App.Folders) $iniBack $sections)
            foreach ($k in @($iniBack.Keys)) { $App.IniValues[$k] = [string]$iniBack[$k] }
        } catch { }
    }
    Set-SwitchGrid $App
    Update-PlayDerived $App
    Load-GameSettingsIntoUi $App
    Set-Status $App "Restored settings from before Trim to fit." "ok"
}

function Show-RebarInputPrompt($App, [string]$Title, [string]$Prompt, [string]$DefaultText = "") {
    $hook = Get-AppOverride $App "PromptText"
    if ($null -ne $hook) { return [string](& $hook $Title $DefaultText) }
    if ($App.Headless) { return "" }
    try {
        Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction SilentlyContinue
        return [string][Microsoft.VisualBasic.Interaction]::InputBox($Prompt, $Title, $DefaultText)
    } catch { return "" }
}

function Ensure-ProfilesStore($App) {
    if ($null -eq $App.ProfilesStore) {
        $App.ProfilesStore = Read-NamedProfiles (Get-ProfilesFilePath $App.Folders)
    }
    $App.ProfilesStore
}

function Update-ProfilesUi($App) {
    $e = $App.El
    if (-not $e.ContainsKey("ProfilePicker")) { return }
    $store = Ensure-ProfilesStore $App
    $wasLoading = $App.Loading
    $App.Loading = $true
    try {
        $names = @($store.profiles.Keys)
        $e.ProfilePicker.ItemsSource = $names
        $e.ProfilePicker.SelectedItem = [string]$store.active
        $isDefault = ([string]$store.active -ceq "Default")
        if ($e.ContainsKey("ProfileRename")) { $e.ProfileRename.IsEnabled = -not $isDefault }
        if ($e.ContainsKey("ProfileDelete")) { $e.ProfileDelete.IsEnabled = -not $isDefault }
    } finally { $App.Loading = $wasLoading }
}

function Invoke-UiProfilePicked($App, $Control, $Info) {
    if ($App.Loading) { return }
    $store = Ensure-ProfilesStore $App
    $want = [string]$App.El.ProfilePicker.SelectedItem
    if ($want -eq "" -or $want -ceq [string]$store.active) { return }
    # Save current active profile snapshot before switching
    $store.profiles[[string]$store.active] = Get-ProfileSnapshotFromSettings $App.Settings $App.IniValues
    $store.active = $want
    $snap = $store.profiles[$want]
    if ($null -ne $snap) {
        $iniChanges = Apply-ProfileSnapshotToSettings $App.Settings $snap
        Save-AppSettings $App
        if (@($iniChanges.Keys).Count -gt 0) {
            $sections = @{}
            foreach ($k in @($iniChanges.Keys)) { $sections[$k] = "picture" }
            try {
                [void](Save-GameSettingsIni (Get-GameSettingsIniPath $App.Folders) $iniChanges $sections)
                foreach ($k in @($iniChanges.Keys)) { $App.IniValues[$k] = [string]$iniChanges[$k] }
            } catch { }
        }
    }
    Save-NamedProfiles $store (Get-ProfilesFilePath $App.Folders)
    Set-SwitchGrid $App
    Update-PlayDerived $App
    Load-GameSettingsIntoUi $App
    Set-Status $App "Switched to profile '$want' (machine-local and DLC settings preserved)." "ok"
}

function Invoke-UiProfileNew($App, $Control, $Info) {
    $store = Ensure-ProfilesStore $App
    $name = (Show-RebarInputPrompt $App "New profile" "Name for the new saved settings profile:" "").Trim()
    if ($name -eq "") { return }
    try {
        $store.profiles[[string]$store.active] = Get-ProfileSnapshotFromSettings $App.Settings $App.IniValues
        $snap = Get-ProfileSnapshotFromSettings $App.Settings $App.IniValues
        $created = New-NamedProfile $store $name $snap
        Save-NamedProfiles $store (Get-ProfilesFilePath $App.Folders)
        Update-ProfilesUi $App
        Set-Status $App "Created profile '$created'." "ok"
    } catch { Set-Status $App $_.Exception.Message "warn" }
}

function Invoke-UiProfileRename($App, $Control, $Info) {
    $store = Ensure-ProfilesStore $App
    $old = [string]$store.active
    if ($old -ceq "Default") { Set-Status $App "The Default profile cannot be renamed." "warn"; return }
    $name = (Show-RebarInputPrompt $App "Rename profile" "New name for profile '$old':" $old).Trim()
    if ($name -eq "" -or $name -ceq $old) { return }
    try {
        $renamed = Rename-NamedProfile $store $old $name
        Save-NamedProfiles $store (Get-ProfilesFilePath $App.Folders)
        Update-ProfilesUi $App
        Set-Status $App "Renamed profile '$old' to '$renamed'." "ok"
    } catch { Set-Status $App $_.Exception.Message "warn" }
}

function Invoke-UiProfileDelete($App, $Control, $Info) {
    $store = Ensure-ProfilesStore $App
    $old = [string]$store.active
    if ($old -ceq "Default") { Set-Status $App "The Default profile cannot be deleted." "warn"; return }
    $ans = Show-RebarDialog -Title "Delete profile" -Kind "question" -Buttons @("Delete", "Cancel") -Message "Delete saved profile '$old'?"
    if ($ans -ne "Delete") { return }
    try {
        Remove-NamedProfile $store $old
        Save-NamedProfiles $store (Get-ProfilesFilePath $App.Folders)
        Update-ProfilesUi $App
        Set-Status $App "Deleted profile '$old'." "ok"
    } catch { Set-Status $App $_.Exception.Message "warn" }
}

function Invoke-UiProfileExport($App, $Control, $Info) {
    $store = Ensure-ProfilesStore $App
    $active = [string]$store.active
    $snap = Get-ProfileSnapshotFromSettings $App.Settings $App.IniValues
    $pick = Get-AppOverride $App "SaveFile"
    $path = ""
    if ($null -ne $pick) { $path = [string](& $pick "ExportProfile") }
    elseif (-not $App.Headless) {
        $dlg = New-Object Microsoft.Win32.SaveFileDialog
        $dlg.Title = "Export Rebar profile"
        $dlg.FileName = ($active -replace '[^A-Za-z0-9_-]', '_') + ".rebar-profile.json"
        $dlg.Filter = "Rebar profile (*.json)|*.json|All files (*.*)|*.*"
        if ($dlg.ShowDialog() -eq $true) { $path = [string]$dlg.FileName }
    }
    if ($path -eq "") { return }
    try {
        [void](Export-NamedProfileJson $active $snap $path)
        Set-Status $App "Profile exported." "ok"
    } catch { Set-Status $App "Export failed: $($_.Exception.Message)" "bad" }
}

function Invoke-UiProfileImport($App, $Control, $Info) {
    $store = Ensure-ProfilesStore $App
    $pick = Get-AppOverride $App "PickFile"
    $path = ""
    if ($null -ne $pick) { $path = [string](& $pick "ImportProfile") }
    elseif (-not $App.Headless) {
        $dlg = New-Object Microsoft.Win32.OpenFileDialog
        $dlg.Title = "Import Rebar profile JSON"
        $dlg.Filter = "Rebar profile (*.json)|*.json|All files (*.*)|*.*"
        if ($dlg.ShowDialog() -eq $true) { $path = [string]$dlg.FileName }
    }
    if ($path -eq "") { return }
    try {
        $imp = Import-NamedProfileJson $path
        $baseName = $imp.Name
        $name = $baseName; $n = 2
        while ($store.profiles.Contains($name)) { $name = "$baseName ($n)"; $n++ }
        $store.profiles[[string]$store.active] = Get-ProfileSnapshotFromSettings $App.Settings $App.IniValues
        [void](New-NamedProfile $store $name $imp.Snapshot)
        $iniChanges = Apply-ProfileSnapshotToSettings $App.Settings $imp.Snapshot
        Save-AppSettings $App
        if (@($iniChanges.Keys).Count -gt 0) {
            $sections = @{}
            foreach ($k in @($iniChanges.Keys)) { $sections[$k] = "picture" }
            try {
                [void](Save-GameSettingsIni (Get-GameSettingsIniPath $App.Folders) $iniChanges $sections)
                foreach ($k in @($iniChanges.Keys)) { $App.IniValues[$k] = [string]$iniChanges[$k] }
            } catch { }
        }
        Save-NamedProfiles $store (Get-ProfilesFilePath $App.Folders)
        Set-SwitchGrid $App
        Update-PlayDerived $App
        Load-GameSettingsIntoUi $App
        Set-Status $App "Imported profile '$name' (machine-local and DLC settings untouched)." "ok"
    } catch { Set-Status $App "Import failed: $($_.Exception.Message)" "bad" }
}

function Invoke-UiGameBrowseBindings($App, $Control, $Info) {
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Title = "bindings.ini for mouse and keyboard"
    $dlg.Filter = "INI files (*.ini)|*.ini|All files (*.*)|*.*"
    $dlg.CheckFileExists = $true
    $cur = [string](Get-SwitchValue $App.Settings "REBAR_MNK_BINDINGS")
    if ($cur -ne "" -and [IO.File]::Exists($cur)) {
        $dlg.InitialDirectory = [IO.Path]::GetDirectoryName($cur)
        $dlg.FileName = [IO.Path]::GetFileName($cur)
    } elseif ($cur -ne "" -and [IO.Directory]::Exists([IO.Path]::GetDirectoryName($cur))) {
        $dlg.InitialDirectory = [IO.Path]::GetDirectoryName($cur)
    } elseif ([string]$App.Folders.DataDir -ne "" -and [IO.Directory]::Exists([string]$App.Folders.DataDir)) {
        $dlg.InitialDirectory = [string]$App.Folders.DataDir
    }
    if (-not $dlg.ShowDialog()) { return }
    Set-SwitchValue $App.Settings "REBAR_MNK_BINDINGS" ([string]$dlg.FileName)
    Save-RebarSettings $App.Settings $App.SettingsPath
    if ($App.GameF1Built) { Update-GameSettingsView $App }
    Set-Status $App ("Bindings file: " + (Get-RebarFriendlyName ([string]$dlg.FileName))) "ok"
}
function Read-PlayView($App) {
    $s = $App.Settings
    $e = $App.El
    if ($e.ConsoleS.IsChecked) { $s.Console = "series-s" }
    elseif ($e.ContainsKey("ConsolePro") -and $e.ConsolePro.IsChecked) { $s.Console = "ps5-pro" }
    else { $s.Console = "series-x" }
    if ($e.ContainsKey("PlayerPicker") -and $e.PlayerPicker.SelectedIndex -ge 0) {
        $s.Player = @(Get-Players)[$e.PlayerPicker.SelectedIndex]
    }
    if ($e.ContainsKey("ContainmentBypass")) { $s.ContainmentBypass = [bool]$e.ContainmentBypass.IsChecked }
    if ($e.ContainsKey("ShowPanel")) { $s.ShowPanel = [bool]$e.ShowPanel.IsChecked }
    if ($e.ContainsKey("FpsOverlay")) { $s.FpsOverlay = [bool]$e.FpsOverlay.IsChecked }
    if ($e.ContainsKey("AutoOpenLog")) { $s.AutoOpenLog = [bool]$e.AutoOpenLog.IsChecked }
    if ($e.ContainsKey("ShowIntro")) { $s.ShowIntro = [bool]$e.ShowIntro.IsChecked }
    if ($e.ContainsKey("ShowIntroMusic")) { $s.ShowIntroMusic = [bool]$e.ShowIntroMusic.IsChecked }
    if ($e.ContainsKey("SkipToIIS")) { $s.SkipToIIS = [bool]$e.SkipToIIS.IsChecked }
    if ($e.ContainsKey("GpuCrashDiagnostics")) { $s.GpuCrashDiagnostics = [bool]$e.GpuCrashDiagnostics.IsChecked }
    if ($e.ContainsKey("AutoMinimize")) { $s.AutoMinimize = [bool]$e.AutoMinimize.IsChecked }
    $s.AdvancedLogging = [bool]$e.AdvancedLogging.IsChecked
    if ($null -ne $e.LogLevel.SelectedItem) { $s.LogLevel = [string]$e.LogLevel.SelectedItem }
    if ($e.SaveChoice.SelectedIndex -ge 0) { $s.SaveChoice = $App.SaveKeys[$e.SaveChoice.SelectedIndex] }
}

function Update-PlayDerived($App) {
    # What follows from the form: the profile note (with anything the reference could not
    # understand) and the "modified" chip, the log level lock.
    $s = $App.Settings
    $e = $App.El
    $preset = (Get-RebarPresets)[[string]$s.Preset]
    $lines = New-Object System.Collections.Generic.List[string]
    if ($null -ne $preset) { $lines.Add([string]$preset.Note) }
    foreach ($w in @(Get-ProfileWarnings)) { $lines.Add("Unrecognised line: $w") }
    $note = $lines -join "`n"
    $e.PresetNote.Text = $note
    if ($note -eq "") { $e.PresetNote.Visibility = "Collapsed" } else { $e.PresetNote.Visibility = "Visible" }
    if (Test-PresetModified $s) { $e.PresetModified.Visibility = "Visible" } else { $e.PresetModified.Visibility = "Collapsed" }
    $e.PresetModified.ToolTip = "Your switches or console differ from this profile's recommendation."
    # Logging settings only take effect with Save run logs on (Logs page); they keep their values.
    $keep = [bool]$s.KeepLogs
    $e.AdvancedLogging.IsEnabled = $keep
    $e.LogLevel.IsEnabled = $keep -and -not [bool]$s.AdvancedLogging
    if (-not $keep) { $e.LogLevel.ToolTip = "Turn on Save run logs on the Logs page first. Until then REBAR_LOG stays at warn." }
    elseif ($s.AdvancedLogging) { $e.LogLevel.ToolTip = "Advanced logging sets REBAR_LOG=info,rebar=debug." }
    else { $e.LogLevel.ToolTip = "REBAR_LOG for the run. info shows fps." }
    if ($keep) {
        $tip = "Sets REBAR_LOG=info,rebar=debug and REBAR_D3D12_DRED=1 (device-removed data). The debug detail needs a diagnostics build; a release build caps its log at info."
        $e.LoggingNeedsKeepLogs.Visibility = "Collapsed"
    } else {
        $tip = "Turn on Save run logs on the Logs page first. Until then Advanced logging does nothing: REBAR_LOG stays at warn and DRED is not set."
        $e.LoggingNeedsKeepLogs.Visibility = "Visible"
    }
    $e.AdvancedLoggingPanel.ToolTip = $tip
    $e.AdvancedLogging.ToolTip = $tip
    Update-ArgvPreview $App
    Update-StemBlurb $App
}

function Invoke-UiPlayOptionChanged($App, $Control, $Info) {
    if ($App.Loading) { return }
    $prevConsole = [string]$App.Settings.Console
    Read-PlayView $App
    if ($null -ne $Control -and [string]$Control.Name -in @("ConsoleX", "ConsoleS", "ConsolePro")) {
        Update-SegmentPill $App "Console" -Animate
        $nowConsole = [string]$App.Settings.Console
        if ($prevConsole -ne $nowConsole) {
            $facts = Get-AppOverride $App "HardwareFacts"
            if ($null -eq $facts) { $facts = Get-CachedHardwareFacts }
            $nvidia = $null -ne $facts -and [string]$facts.Gpu -match 'NVIDIA|GeForce|RTX|Quadro'
            $ini = Get-ConsoleQualityIniChanges $prevConsole $nowConsole $App.IniValues $nvidia
            if (@($ini.Keys).Count -gt 0) {
                $sections = @{}
                foreach ($k in @($ini.Keys)) { $sections[$k] = "picture" }
                try {
                    [void](Save-GameSettingsIni (Get-GameSettingsIniPath $App.Folders) $ini $sections)
                    foreach ($k in @($ini.Keys)) { $App.IniValues[$k] = [string]$ini[$k] }
                    if ($App.GameF1Built) { Load-GameSettingsIntoUi $App }
                } catch { }
            }
            $switches = Get-ConsoleQualitySwitchChanges $prevConsole $nowConsole $App.Settings $nvidia
            foreach ($k in @($switches.Keys)) { Set-SwitchValue $App.Settings $k ([string]$switches[$k]) }
            if (@($switches.Keys).Count -gt 0) {
                try { Set-SwitchGrid $App } catch { }
                if ($App.GameF1Built) { try { Update-GameSettingsView $App } catch { } }
            }
            if ($nowConsole -eq "ps5-pro" -and $null -ne $facts -and [double]$facts.VramGb -gt 0 -and [double]$facts.VramGb -lt 11.5) {
                Set-Status $App "PS5 Pro detail needs 12 GB VRAM." "warn"
            }
        }
    }
    Update-PlayDerived $App
    Save-AppSettings $App
    Update-ReadyState $App
}
function Invoke-UiContainmentBypassChanged($App, $Control, $Info) {
    if ($App.Loading) { return }
    Read-PlayView $App
    Save-AppSettings $App
    Update-ReadyState $App
    if ($App.Settings.ContainmentBypass) {
        Set-Status $App "Containment bypass on: Launch will skip the firewall block (local-dev only)." "warn"
    } else {
        Set-Status $App "Containment required again." "info"
    }
}

function Invoke-UiCopyArgv($App, $Control, $Info) {
    Read-PlayView $App
    $exe = [string]$App.Settings.Exe
    if ($exe -eq "") { $exe = "rebar.exe" }
    $line = "$(Format-PlayArg $exe) $(Get-GameArguments $App.Settings $App.Folders)"
    $envText = Get-LaunchEnvironmentText $App.Settings $App.Folders
    if ($envText -ne "") { $line = $envText + "`r`n" + $line }
    if ($App.Headless) { $App.Opened.Add("clipboard: $line"); return }
    try {
        [System.Windows.Clipboard]::SetText($line)
        Set-Status $App "Copied the environment and command line to the clipboard." "ok"
    } catch {
        Set-Status $App "Clipboard failed: $($_.Exception.Message)" "warn"
    }
}

function Invoke-UiApplyDynamicProfile($App, $Control, $Info) {
    # Use recommended (Play and Game Settings): every recommendation still open, one at a time.
    [void](Invoke-UiRecommendationQueue $App -All)
}

function Invoke-UiResetPlayDefaults($App, $Control, $Info) {
    $name = [string]$App.Settings.Preset
    if ($name -eq "" -or -not (Get-RebarPresets).Contains($name)) { $name = Get-DefaultPresetName }
    $answer = Show-RebarDialog -Title "Back to the profile?" -Kind "question" -Buttons @("Reset", "Cancel") `
        -Message "Puts the console and every switch back to '$(Get-PresetLabel $name)' as larp recommends it now, and turns the F9 panel off."
    if ($answer -ne "Reset") { return }
    Set-SettingsPreset -Settings $App.Settings -Preset $name
    $App.Settings.ShowPanel = $false
    Set-PlayView $App
    Set-SwitchGrid $App
    Save-AppSettings $App
    Set-Status $App "Reset to the profile's recommendation." "ok"
}
function Invoke-UiExportLaunchScript($App, [string]$Kind) {
    if ($App.Headless) { return }
    Read-PlayView $App
    $pick = New-Object Microsoft.Win32.SaveFileDialog
    $pick.Title = "Export launch .$Kind"
    if ($Kind -eq "ps1") {
        $pick.Filter = "PowerShell (*.ps1)|*.ps1"
        $pick.FileName = "rebar-play.ps1"
    } else {
        $pick.Filter = "Command script (*.cmd)|*.cmd"
        $pick.FileName = "rebar-play.cmd"
    }
    if ($pick.ShowDialog($App.Window) -ne $true) { return }
    try {
        [void](Export-LaunchScript $App.Settings $App.Folders $pick.FileName $Kind)
        Set-Status $App "Launch script saved." "ok"
    } catch {
        [void](Show-RebarDialog -Title "Export failed" -Kind "error" -Message $_.Exception.Message)
    }
}
function Invoke-UiExportCmd($App, $Control, $Info) { Invoke-UiExportLaunchScript $App "cmd" }
function Invoke-UiExportPs1($App, $Control, $Info) { Invoke-UiExportLaunchScript $App "ps1" }

function Invoke-UiOpenRunFolderPlay($App, $Control, $Info) {
    $dir = ""
    if ($null -ne $App.Run -and [string]$App.Run.Dir -ne "") { $dir = [string]$App.Run.Dir }
    if ($dir -eq "") { $dir = Get-LastRunDir (Get-RunsDir $App.Folders $App.Settings) }
    if ($dir -eq "") { Set-Status $App "No run folder yet." "warn"; return }
    Open-UiFolder $App $dir -What "run folder"
}

function Invoke-UiRevealLogPlay($App, $Control, $Info) {
    $dir = ""
    if ($null -ne $App.Run -and [string]$App.Run.Dir -ne "") { $dir = [string]$App.Run.Dir }
    if ($dir -eq "") { $dir = Get-LastRunDir (Get-RunsDir $App.Folders $App.Settings) }
    if ($dir -eq "") { Set-Status $App "No run log yet." "warn"; return }
    Open-UiTextFile $App ([IO.Path]::Combine($dir, "game.log"))
}

function Invoke-UiRestartSame($App, $Control, $Info) {
    if ($null -ne $App.Run -and $App.Run.Started -and -not $App.Run.Completed) {
        $answer = Show-RebarDialog -Title "Restart?" -Kind "question" -Buttons @("Stop and relaunch", "Cancel") `
            -Message "Ends the current run, then launches again with the same settings."
        if ($answer -ne "Stop and relaunch") { return }
        Stop-Run $App.Run "restart from the launcher"
        $deadline = [DateTime]::UtcNow.AddSeconds(8)
        while ($null -ne $App.Run -and -not $App.Run.Completed -and [DateTime]::UtcNow -lt $deadline) {
            Start-Sleep -Milliseconds 120
            try { Update-RunView $App } catch { }
        }
    }
    Invoke-UiLaunch $App $null $null
}

function Invoke-UiPresetPicked($App, $Control, $Info) {
    # Picking a profile replaces console and the whole grid with its recommendation; it asks
    # before it drops rows the user added or changed.
    if ($App.Loading) { return }
    $label = [string]$App.El.PresetPicker.SelectedItem
    $new = Get-PresetIdForLabel $label
    $old = [string]$App.Settings.Preset
    if ($new -eq "" -or $new -eq $old) { return }
    Read-SwitchGrid $App
    $custom = @(Get-CustomSwitchRows $App.Settings)
    if ($custom.Count -gt 0) {
        $answer = Show-RebarDialog -Title "Drop your custom switches?" -Kind "question" -Buttons @("Drop them and switch", "Keep my switches") `
            -Message "'$label' replaces the whole switch grid. These $($custom.Count) row(s) are not part of '$(Get-PresetLabel $old)' as it is, and would be dropped:" `
            -Details (($custom | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join "`r`n")
        if ($answer -ne "Drop them and switch") {
            $App.Loading = $true
            try { $App.El.PresetPicker.SelectedItem = (Get-PresetLabel $old) } finally { $App.Loading = $false }
            return
        }
    }
    Set-SettingsPreset -Settings $App.Settings -Preset $new
    Set-PlayView $App
    Set-SwitchGrid $App
    Save-AppSettings $App
    Set-Status $App "Profile: $label" "info"
}

# ---------------------------------------------------------------- Play: launch, run, stop

function Update-ReadyState($App) {
    # The Launch card's headline, the Launch/Stop swap, the shimmer and the status pulse.
    $e = $App.El
    $running = $null -ne $App.Run -and $App.Run.Started -and -not $App.Run.Completed
    if ($running) {
        $e.Launch.Visibility = "Collapsed"; $e.Stop.Visibility = "Visible"
        $e.ReadyText.Text = "Running"
        $e.ReadyDot.Fill = Get-UiBrush $App "Teal"
        Set-Pulse $e.ReadyDot $true
        Set-Shimmer $e.Launch $false
        return
    }
    Set-Pulse $e.ReadyDot $false
    $e.Launch.Visibility = "Visible"; $e.Stop.Visibility = "Collapsed"
    $exe = [string]$App.Settings.Exe
    $game = (Get-RebarPaths $App.Folders).GameExe
    $text = "Ready to launch"; $brush = "Ok"
    $busy = @($App.HeldLocks).Count -gt 0
    $foreign = @($App.HeldLocks | Where-Object { -not $_.Mine })
    if ($null -ne $App.Intro -and $App.Intro.Running) { $text = "Starting..."; $brush = "Gold" }
    elseif ($App.PendingLaunch) { $text = "Checking game files..."; $brush = "Sky" }
    elseif ($foreign.Count -gt 0) { $text = "PC busy: $($foreign[0].Holder)"; $brush = "Gold" }
    elseif ($busy) { $text = Get-OwnLockText @($App.HeldLocks)[0]; $brush = "Sky" }   # this window's own preload
    elseif ($exe -eq "" -or -not [IO.File]::Exists($exe)) { $text = "Pick a build"; $brush = "Dim" }
    elseif ((Get-ContainmentError $App.Containment) -ne "") { $text = "Containment check failed"; $brush = "Bad" }
    elseif (($null -eq $App.Containment -or -not $App.Containment.Contained) -and -not ($App.Settings.Contains("ContainmentBypass") -and [bool]$App.Settings.ContainmentBypass)) { $text = "Build not contained"; $brush = "Bad" }
    elseif (($null -eq $App.Containment -or -not $App.Containment.Contained) -and ($App.Settings.Contains("ContainmentBypass") -and [bool]$App.Settings.ContainmentBypass)) { $text = "Ready (containment bypass)"; $brush = "Gold" }
    elseif (-not [IO.File]::Exists($game)) { $text = "Game folder not found"; $brush = "Bad" }
    elseif ((Get-CachedSha256 $exe $App.HashCache) -eq "") { $text = "Hashing the build..."; $brush = "Sky" }
    $e.ReadyText.Text = $text
    $e.ReadyText.ToolTip = $text
    $e.ReadyDot.Fill = Get-UiBrush $App $brush
    # Start-Run records the build's SHA-256; Launch waits for the background hash so that never
    # happens on this thread.
    $introBusy = $null -ne $App.Intro -and [bool]$App.Intro.Running
    $e.Launch.IsEnabled = -not $introBusy -and -not $App.PendingLaunch -and -not $busy -and $text -notin "Hashing the build...", "Pick a build"
    Set-Shimmer $e.Launch ($brush -eq "Ok")
}

function Set-LaunchProblems($App, [string[]]$Lines) {
    $e = $App.El
    if (@($Lines).Count -eq 0) { $e.LaunchProblemsBox.Visibility = "Collapsed"; $e.LaunchProblems.Text = ""; return }
    $e.LaunchProblems.Text = (@($Lines) | ForEach-Object { "- $_" }) -join "`n"
    $e.LaunchProblemsBox.Visibility = "Visible"
}

function Test-ShouldPromptShaderWarmup($App) {
    # True when selected build is valid, all pre-launch checks pass, and the preload has not been run for it.
    if ($null -eq $App -or $null -ne $App.Warmup) { return $false }
    $exe = [string]$App.Settings.Exe
    if ($exe -eq "" -or -not [IO.File]::Exists($exe)) { return $false }
    $bypass = $App.Settings.Contains("ContainmentBypass") -and [bool]$App.Settings.ContainmentBypass
    if (($null -eq $App.Containment -or -not $App.Containment.Contained) -and -not $bypass) { return $false }
    $game = (Get-RebarPaths $App.Folders).GameExe
    if (-not [IO.File]::Exists($game)) { return $false }
    if (@($App.HeldLocks).Count -gt 0) { return $false }
    if (@(Get-SettingsProblems $App.Settings).Count -gt 0) { return $false }
    if ((Get-CachedSha256 $exe $App.HashCache) -eq "") { return $false }
    -not (Test-SelectedBuildShadersWarm $App)
}

function Invoke-LaunchWithWarmupCheck($App) {
    if (-not $App.Headless -and (Test-ShouldPromptShaderWarmup $App)) {
        $answer = Show-RebarDialog -Title "Pipelines not preloaded" -Kind "question" -Buttons @("Preload & Launch", "Launch anyway", "Cancel") `
            -Message "The pipeline preload has not been run for this build yet. It makes the pipelines earlier runs listed and exits, so the first menu hold at the next start is short."
        if ($answer -eq "Preload & Launch") {
            [void](Start-UiWarmup $App -LaunchAfter)
            return
        }
        if ($answer -ne "Launch anyway") {
            Set-Status $App "Launch cancelled." "info"
            return
        }
    }
    Invoke-StartRun $App
}

function Invoke-UiLaunch($App, $Control, $Info) {
    if ($null -ne $App.Run -and $App.Run.Started -and -not $App.Run.Completed) { return }
    if ($App.PendingLaunch -or $null -ne $App.Warmup) { return }
    Read-PlayView $App
    Read-SwitchGrid $App
    Save-AppSettings $App
    Set-LaunchProblems $App @()
    if (-not $App.Headless) {
        if ($App.Settings.Contains("ContainmentBypass") -and [bool]$App.Settings.ContainmentBypass -and ($null -eq $App.Containment -or -not $App.Containment.Contained)) {
            $answer = Show-RebarDialog -Title "Skip containment?" -Kind "warn" -Buttons @("Launch anyway", "Cancel") `
                -Message "Containment bypass is on. The build is not firewalled. Use only for local development."
            if ($answer -ne "Launch anyway") {
                Set-Status $App "Launch cancelled: containment bypass declined." "warn"
                return
            }
        }
        $removed = Remove-UnsignedD3d12 ([string]$App.Settings.Exe)
        if ($removed) {
            [void](Show-RebarDialog -Title "Direct3D 12" -Kind "warn" -Message $removed)
        }
        $page = Get-LivePageFileWarning
        if ($page) {
            $answer = Show-RebarDialog -Title "Page file" -Kind "warn" -Buttons @("Cancel", "Play anyway") -Message $page
            if ($answer -ne "Play anyway") {
                Set-Status $App "Launch cancelled: the page file is too small." "warn"
                return
            }
        }
        if (-not (Invoke-UiAutoRuntimesBeforeLaunch $App)) { return }
        if (-not (Confirm-UiLaunchWarnings $App)) { return }
    }
    # Before the first launch, and whenever a key game file changed since the last passing check.
    $game = (Get-RebarPaths $App.Folders).GameExe
    if ($null -ne $App.Reference -and [IO.File]::Exists($game) -and (Test-GameCheckNeeded $App.CheckCache $App.Reference $App.Folders.GameDir)) {
        if (Start-UiGameCheck $App) {
            $App.PendingLaunch = $true
            Set-Status $App "Checking the game files before this launch..." "info"
            Update-ReadyState $App
            return
        }
    }
    Invoke-LaunchWithWarmupCheck $App
}

function Complete-PendingLaunch($App, $Result, [string]$ErrorText) {
    $App.PendingLaunch = $false
    Update-ReadyState $App
    if ($null -eq $Result -or -not $Result.Passed) {
        $summary = "The game file check could not run: $ErrorText"
        $details = ""
        if ($null -ne $Result) {
            $summary = Get-GameCheckSummary $Result
            $details = (@($Result.Rows | Where-Object { $_.Result -ne "OK" }) | ForEach-Object { "{0,-10} {1}  {2}" -f $_.Result, $_.Path, $_.Detail }) -join "`r`n"
        }
        $answer = Show-RebarDialog -Title "Your game files differ" -Kind "warn" -Buttons @("Launch anyway", "Cancel") `
            -Message "$summary. Launch is not blocked, but results may differ from the reference build." -Details $details
        if ($answer -ne "Launch anyway") { Set-Status $App "Launch cancelled after the game file check." "warn"; return }
    }
    Invoke-LaunchWithWarmupCheck $App
}

function Invoke-StartRun($App) {
    $state = Start-Run (Copy-RebarSettings $App.Settings) $App.Folders $App.HashCache
    if (-not $state.Started) {
        Set-LaunchProblems $App $state.Problems
        Set-Status $App "Not launched: $(@($state.Problems)[0])" "bad"
        Update-Containment $App
        return
    }
    $App.Run = $state
    Set-UiRunCaption $App ([string]$state.Name)
    $App.El.PeakMem.Text = "-"
    $notes = ""
    if (@($state.Notes).Count -gt 0) { $notes = " (" + (@($state.Notes) -join "; ") + ")" }
    Set-Status $App "Running $(Get-RunLabel ([string]$state.Name))$notes." "run"
    Update-ReadyState $App
    Update-RunView $App
    Set-WindowForRun $App $true
}

function Set-WindowForRun($App, [bool]$Running) {
    # Minimise while playing: the window goes to the task bar when the game starts and is brought
    # back, only if this put it there, when the run ends. Never in a headless (test) window.
    if ($App.Headless -or $null -eq $App.Window) { return }
    if ($Running) {
        if ($App.Settings.Contains("AutoMinimize") -and -not [bool]$App.Settings.AutoMinimize) { return }
        if ([string]$App.Window.WindowState -eq "Minimized") { return }
        $App.Window.WindowState = [System.Windows.WindowState]::Minimized
        $App.MinimizedForRun = $true
    } elseif ($App.ContainsKey("MinimizedForRun") -and [bool]$App.MinimizedForRun) {
        $App.MinimizedForRun = $false
        if ([string]$App.Window.WindowState -eq "Minimized") { $App.Window.WindowState = [System.Windows.WindowState]::Normal }
    }
}

function Invoke-UiStop($App, $Control, $Info) {
    if ($null -eq $App.Run -or $App.Run.Completed) { return }
    $kept = ""
    if ($App.Run.Dir -ne "") { $kept = " The run logs are kept." }
    $answer = Show-RebarDialog -Title "End the game now?" -Kind "question" -Buttons @("End the game", "Keep playing") `
        -Message "Stop ends the game and every process it started.$kept"
    if ($answer -eq "End the game" -and -not $App.Run.Completed) {
        Stop-Run $App.Run "stopped from the launcher"
        Set-Status $App "Stopping the game..." "warn"
    }
}

function Update-Memory($App) {
    if ($null -eq $App.Memory) { $App.Memory = New-Object Microsoft.VisualBasic.Devices.ComputerInfo }
    $free = $App.Memory.AvailablePhysicalMemory / 1GB
    $App.El.MemFree.Text = "{0:N1} GB" -f $free
    if ($App.Settings.GuardOn) { $App.El.GuardNote.Text = "guard at $($App.Settings.GuardGB) GB" } else { $App.El.GuardNote.Text = "guard off" }
}

function Update-RunView($App) {
    $r = $App.Run
    $e = $App.El
    if ($null -eq $r) { return }
    $elapsed = ""
    if ($null -ne $r.Clock) {
        $elapsed = Format-Elapsed $r.Clock.Elapsed
        $e.RunTimer.Text = $elapsed
    }
    if ($r.PrivateGB -gt 0) { $e.MemPrivate.Text = "{0:N1} GB" -f $r.PrivateGB }
    if ($r.PeakPrivate -gt 0) { $e.PeakMem.Text = "{0:N1} GB" -f $r.PeakPrivate }
    if ($r.AvailableGB -gt 0) { $e.MemFree.Text = "{0:N1} GB" -f $r.AvailableGB }
    $dot = Get-Dot
    if (-not [bool]$r.Settings.KeepLogs) { $e.Fps.Text = "-"; $e.FpsNote.Text = $(if ($elapsed -ne "") { "$elapsed $dot needs Save run logs" } else { "needs Save run logs" }) }
    elseif (-not (Test-FpsLogged $r.Settings)) { $e.Fps.Text = "-"; $e.FpsNote.Text = $(if ($elapsed -ne "") { "$elapsed $dot needs Log level info" } else { "needs Log level info" }) }
    elseif ([string]$r.Fps -match '^([0-9.]+) fps, ([0-9.]+) ms/frame$') {
        # The title's frames; with frame generation, what is shown in brackets (as the F9 panel).
        $e.Fps.Text = $Matches[1]; $e.FpsNote.Text = $(if ($elapsed -ne "") { "$elapsed $dot $($Matches[2]) ms/frame" } else { "$($Matches[2]) ms per frame" })
        if ([string]$r.ShownFps -match '^([0-9.]+) (.+)$') {
            $e.Fps.Text = "{0} ({1:N0})" -f $e.Fps.Text, [double]$Matches[1]
            $e.FpsNote.Text += "; {0:N0} shown with {1} frame generation" -f [double]$Matches[1], $Matches[2]
        }
    }
    else { $e.Fps.Text = "-"; $e.FpsNote.Text = $(if ($elapsed -ne "") { "$elapsed $dot waiting for the log" } else { "waiting for the log" }) }
    Update-LiveTelemetry $App
}

function Invoke-UiRunTick($App, $Control, $Info) {
    # Once a second. A failure is shown on the status line, not as a dialog every second.
    try {
        $r = $App.Run
        if ($null -ne $r -and $r.Started -and -not $r.Completed) {
            [void](Update-Run $r)
            Update-RunView $App
            if ($r.Completed) { Complete-RunView $App }
        } else {
            Update-Memory $App
            Update-LiveTelemetry $App
        }
        Update-LockState $App
    } catch {
        Set-Status $App "Status update failed: $($_.Exception.Message)" "bad"
        if ($null -ne $App.Run -and $App.Run.Completed) { Complete-RunView $App }
    }
}

function Complete-RunView($App) {
    # The run is over: say how it ended, and always give Launch back.
    $r = $App.Run
    try {
        $dot = Get-Dot
        $elapsed = ""
        if ($null -ne $r.Clock) { $elapsed = Format-Elapsed $r.Clock.Elapsed }
        $kind = "ok"
        if ($r.StopReason -like "memory guard*" -or ($r.StopReason -eq "exited" -and $null -ne $r.ExitCode -and $r.ExitCode -ne 0)) { $kind = "warn" }
        Set-Status $App "Run $(Get-RunLabel ([string]$r.Name)) ended: $($r.StopReason), exit $r.ExitCode  $dot  $elapsed" $kind
        $ended = @($r.Errors.ToArray()) + @(if ([string]$r.Diagnosis -ne "") { [string]$r.Diagnosis })
        if ($ended.Count -gt 0) { Set-LaunchProblems $App ([string[]]$ended) }
        if ($App.Settings.Contains("AutoOpenLog") -and [bool]$App.Settings.AutoOpenLog -and [bool]$App.Settings.KeepLogs -and [string]$r.Dir -ne "") {
            $log = [IO.Path]::Combine([string]$r.Dir, "game.log")
            if ([IO.File]::Exists($log)) { Open-UiTextFile $App $log }
        }
    } finally {
        try { Set-WindowForRun $App $false } catch { }
        try { Update-LockState $App -Force } catch { Set-Status $App "Could not read the machine locks: $($_.Exception.Message)" "warn" }   # rebar.lock is gone now
        Update-ReadyState $App
        Update-LogsView $App
        Update-PreloadView $App
    }
}

# ---------------------------------------------------------------- Play: machine locks

function Update-LockState($App, [switch]$Force) {
    # Reads the machine locks (each file's existence and first line; cheap, so the run timer calls
    # it every second) and redraws what depends on them when they changed.
    $held = @(Get-HeldLocks (Get-RebarPaths $App.Folders).OwnLock @($App.Settings.LockFiles))
    $key = (@($held) | ForEach-Object { "$($_.Path)|$($_.Holder)" }) -join "`n"
    if (-not $Force -and $key -ceq $App.LockKey) { return }
    $App.LockKey = $key
    $App.HeldLocks = $held
    $e = $App.El
    $foreign = @($held | Where-Object { -not $_.Mine })
    if ($held.Count -eq 0) { $e.LockBox.Visibility = "Collapsed"; $e.LockText.Text = "" }
    elseif ($foreign.Count -gt 0) {
        $lines = @($foreign | ForEach-Object { "$($_.Path) is held by '$($_.Holder)'." })
        $e.LockText.Text = ($lines -join "`n") + "`nAnother job is using this PC. Launch and Preload wait until it is gone; Rebar checks every second."
        $e.LockCheck.Visibility = "Visible"
        $e.LockBox.Visibility = "Visible"
    } else {
        # Only our own rebar.lock: this window's run or preload, not another job.
        $e.LockText.Text = "$(Get-OwnLockText $held[0]). Launch and Preload wait until it ends."
        $e.LockCheck.Visibility = "Collapsed"
        $e.LockBox.Visibility = "Visible"
    }
    Update-ReadyState $App
    Update-PreloadView $App
}

function Get-OwnLockText($Lock) {
    # What this window's own rebar.lock means, for the Play page.
    if ($Lock.Kind -eq "preload") { "Preload running from this window" } else { "Game running from this window" }
}

function Invoke-UiLockCheck($App, $Control, $Info) {
    Update-LockState $App -Force
    if (@($App.HeldLocks).Count -gt 0) { Set-Status $App "The PC is still busy. A lock file is held." "warn" }
    else { Set-Status $App "No machine lock is held." "ok" }
}

# ---------------------------------------------------------------- polling (jobs, preload, compile)

function Invoke-UiPollTick($App, $Control, $Info) {
    try {
        Update-UiJobs $App
        Watch-UiModsUpdateJobs $App
        if ([bool]$App.UpdateOfferPending -and -not (Test-UiIntroRunning $App)) { Request-UiUpdateOffer $App }
        Update-HashJob $App
        Update-CheckJob $App
        Update-WarmupUi $App
        Update-IntroMusicChrome $App
        $App.PreloadTick++
        if ($App.PreloadTick % 5 -eq 0) {
            Update-PreloadJob $App
            Update-CompileUse $App
            Complete-ContainmentBlock $App
            Complete-RuntimeFetch $App
            Update-ModDownloadsWatch $App
        }
    } catch {
        Set-Status $App "Background update failed: $($_.Exception.Message)" "bad"
    }
}

function Update-IntroMusicChrome($App) {
    if ($null -eq $App -or -not $App.El.ContainsKey("IntroMusicPanel")) { return }
    if (-not $App.IntroMusicSession) {
        Hide-IntroMusicPanel $App
        return
    }
    if ($null -eq $App.IntroMusicStarted) { return }
    try {
        $ms = Get-IntroMusicMs $App
        if ($ms -lt 0 -and -not $App.IntroMusicPaused) {
            Hide-IntroMusicPanel $App
            return
        }
        # Looping soundtrack: if MCI stopped without pause, restart; never tear down the session.
        if (-not $App.IntroMusicPaused -and ($App.IntroMusic -eq "mci" -or [string]$App.IntroMusicKind -eq "mci")) {
            Ensure-IntroMciType
            $buf = New-Object System.Text.StringBuilder 64
            [void][RebarIntroMci]::Send("status IntroMus mode", $buf, $buf.Capacity, [IntPtr]::Zero)
            $mode = $buf.ToString()
            if ($mode -match "paused") { $App.IntroMusicPaused = $true }
            elseif ($mode -match "stopped") { Loop-IntroMusic $App }
        }
        Show-IntroMusicPanel $App
    } catch {
        Hide-IntroMusicPanel $App
    }
}

function Update-HashJob($App) {
    $job = $App.HashJob
    if ($null -eq $job) { return }
    if (-not $job.Handle.IsCompleted) { Update-BuildDetails $App; return }
    Stop-FileHashJob $job 1000
    $App.HashJob = $null
    $errors = @($job.Results.Keys | Where-Object { ([string]$job.Results[$_]).StartsWith("error:") })
    if ($errors.Count -gt 0) { Set-Status $App "Could not hash $($errors.Count) build(s): $($job.Results[$errors[0]])" "warn" }
    Update-BuildDetails $App
    Update-ReadyState $App
    Update-PreloadView $App
    if ($App.HashPending) { $App.HashPending = $false; Start-BuildHashing $App }
}

# ---------------------------------------------------------------- Game files

function Start-UiGameCheck($App) {
    # Starts the background check; $false when it cannot (already running, or no reference).
    if ($null -ne $App.CheckJob) { return $false }
    if ($null -eq $App.Reference) {
        Update-GameFilesStatus $App
        [void](Show-RebarDialog -Title "No reference list" -Kind "error" -Message "The reference list could not be read, so there is nothing to check against." -Details ([string]$App.ReferenceError))
        return $false
    }
    $App.CheckError = ""
    $App.CheckJob = Start-GameCheckJob $App.Reference ([string]$App.Folders.GameDir) $App.CheckCache.Hashes
    $App.CheckShown = -1
    $App.El.CheckRun.IsEnabled = $false
    $App.El.CheckRows.ItemsSource = @()
    $App.El.CheckEmpty.Visibility = "Collapsed"
    $App.El.CheckSummary.Text = "Checking..."
    Set-Shimmer $App.El.CheckProgress $true 900
    Update-GameFilesStatus $App
    $true
}

function Invoke-UiCheckRun($App, $Control, $Info) {
    if (Start-UiGameCheck $App) { Set-Status $App "Checking the game files..." "info" }
}

function ConvertTo-CheckRow($Row) {
    $size = "-"
    if ($null -ne $Row.Size) { $size = Format-Bytes $Row.Size }
    $short = "-"
    if ([string]$Row.Short -ne "") { $short = $Row.Short }
    $tip = "SHA-256 $($Row.Sha256)"
    if ([string]$Row.Sha256 -eq "") { $tip = "not hashed" }
    if ([string]$Row.ExpectedSha256 -ne "" -and $Row.ExpectedSha256 -ne $Row.Sha256) { $tip += "`nexpected $($Row.ExpectedSha256)" }
    $tip += "`nClick to copy."
    $shown = [string]$Row.Path
    try { if ($shown -ne "") { $shown = [IO.Path]::GetFileName($shown) } } catch { }
    [pscustomobject]@{ Result = $Row.Result; Path = $shown; FullPath = [string]$Row.Path; SizeText = $size; Short = $short; Sha256 = [string]$Row.Sha256; HashTip = $tip; Detail = [string]$Row.Detail }
}

function Update-CheckJob($App) {
    $job = $App.CheckJob
    if ($null -eq $job) { return }
    $p = $job.Progress
    $total = [Math]::Max(1, [int]$p.Total)
    $App.El.CheckProgress.Maximum = $total
    $App.El.CheckProgress.Value = [int]$p.Done
    $rows = @($p.Rows)
    if ($rows.Count -ne $App.CheckShown) {
        $App.CheckShown = $rows.Count
        $App.El.CheckRows.ItemsSource = @($rows | ForEach-Object { ConvertTo-CheckRow $_ })
    }
    if ([string]$p.Current -ne "") {
        $App.El.CheckCurrent.Text = "Checking file $([Math]::Min([int]$p.Done + 1, $total)) of $total"
        $App.El.CheckCurrent.ToolTip = [string]$p.Current
    }
    if (-not $job.Handle.IsCompleted) { return }

    $result = Stop-GameCheckJob $job 2000
    $App.CheckJob = $null
    $App.El.CheckRun.IsEnabled = $true
    Set-Shimmer $App.El.CheckProgress $false
    $errorText = [string]$job.Progress.Error
    if ($null -ne $result) {
        $App.CheckError = ""
        $App.CheckResult = $result
        try {
            [void][IO.Directory]::CreateDirectory([string]$App.Folders.Root)
            Save-GameCheckCache $App.CheckCache $result (Get-GameCheckCachePath $App.Folders)
        } catch { Set-Status $App "The check ran, but its cache could not be saved: $($_.Exception.Message)" "warn" }
        $kind = "ok"
        if (-not $result.Passed) { $kind = "warn" }
        Set-Status $App (Get-GameCheckSummary $result) $kind
    } else {
        $App.CheckResult = $null
        if ($errorText -ne "") { $App.CheckError = $errorText } else { $App.CheckError = "check failed" }
        $App.El.CheckSummary.Text = "The check failed: $($App.CheckError)"
        Set-Status $App "The game file check failed: $($App.CheckError)" "bad"
    }
    Set-CheckView $App
    if ($App.PendingLaunch) { Complete-PendingLaunch $App $result $errorText }
}

function Set-CheckView($App) {
    # The Game files page and the bottom-left status indicator, from the last result (or cache).
    $e = $App.El
    $ref = $App.Reference
    $dot = Get-Dot
    if ($null -eq $ref) {
        $e.CheckReference.Text = "The reference list could not be read."
        $e.CheckReference.ToolTip = [string]$App.ReferenceError
        $e.CheckRun.IsEnabled = $false
        Update-GameFilesStatus $App
        return
    }
    $title = $ref.Title
    if ($title -eq "") { $title = "Reference" }
    $gameLabel = Get-RebarPathLabel ([string]$App.Folders.GameDir)
    if ($gameLabel -eq "") { $gameLabel = "No game folder" }
    $e.CheckReference.Text = "$title $($ref.Version)  $dot  $($ref.TitleId)  $dot  $(@($ref.Files).Count) files  $dot  $gameLabel"
    $e.CheckReference.ToolTip = [string]$App.Folders.GameDir
    if ($null -ne $App.CheckJob) { Update-GameFilesStatus $App; return }
    $r = $App.CheckResult
    if ($null -ne $r) {
        $e.CheckSummary.Text = Get-GameCheckSummary $r
        $e.CheckRows.ItemsSource = @($r.Rows | ForEach-Object { ConvertTo-CheckRow $_ })
        $e.CheckEmpty.Visibility = "Collapsed"
        $e.CheckProgress.Maximum = [Math]::Max(1, @($r.Rows).Count)
        $e.CheckProgress.Value = @($r.Rows).Count
        $e.CheckCurrent.Text = "Checked at {0:HH:mm:ss}" -f $r.Checked
        Update-GameFilesStatus $App
        return
    }
    if ($e.CheckRows.Items.Count -gt 0) {
        $e.CheckEmpty.Visibility = "Collapsed"
    } else {
        $e.CheckEmpty.Visibility = "Visible"
    }
    if ([string]$App.CheckError -ne "") {
        $e.CheckSummary.Text = "The check failed: $($App.CheckError)"
        $e.CheckEmptyText.Text = "Click Check game files to try again."
    } elseif (-not (Test-GameCheckNeeded $App.CheckCache $ref ([string]$App.Folders.GameDir))) {
        $e.CheckSummary.Text = "Last check passed against $($ref.Version)"
        $e.CheckEmptyText.Text = "Key files unchanged since last check. Click Check Files to verify again."
    } else {
        $e.CheckSummary.Text = "Not checked yet"
        $e.CheckEmptyText.Text = "Click Check game files to hash key files (also runs automatically before first launch)."
    }
    Update-GameFilesStatus $App
}

function Invoke-UiCopyHash($App, $Control, $Info) {
    $button = $Info.OriginalSource
    if ($button -isnot [System.Windows.Controls.Button]) { return }
    $hash = [string]$button.Tag
    if ($hash -eq "") { return }
    if (-not $App.Headless) { [System.Windows.Clipboard]::SetText($hash) }
    Set-Status $App "Copied SHA-256 $hash" "ok"
}

# ---------------------------------------------------------------- Build & Tools

function Get-PrereqRows([string[]]$Missing, [string]$SourceDir) {
    # The prerequisites as rows (Ok, Text): each missing sentence, or one line saying it is there.
    $groups = [ordered]@{
        source = @{ Ok = "Cargo.toml and rust-toolchain.toml in the source folder"; Match = '^(Source folder|Cargo\.toml|rust-toolchain\.toml)' }
        cargo  = @{ Ok = "cargo (rustup)"; Match = '^cargo' }
        msvc   = @{ Ok = "Visual Studio Build Tools with MSVC x64"; Match = '^(vswhere|MSVC)' }
    }
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($g in $groups.Values) {
        $hits = @($Missing | Where-Object { $_ -match $g.Match })
        if ($hits.Count -eq 0) { $rows.Add([pscustomobject]@{ Ok = $true; Text = $g.Ok }) }
        else { foreach ($h in $hits) { $rows.Add([pscustomobject]@{ Ok = $false; Text = $h }) } }
    }
    $rows.ToArray()
}

function Get-CompileProfile($App) { if ($App.El.ProfileRelease.IsChecked) { "release" } else { "diag" } }

function Update-ToolsView($App, [switch]$Recheck) {
    $e = $App.El
    $src = [string]$App.Folders.SourceDir
    if ($src -eq "") {
        $e.CompileSource.Text = "Not set"
        $e.CompileSource.ToolTip = "Choose a source folder in Settings"
        $e.CompileSource.Foreground = Get-UiBrush $App "Muted"
    } else {
        $e.CompileSource.Text = Get-RebarPathLabel $src
        $e.CompileSource.ToolTip = $src
        $e.CompileSource.Foreground = Get-UiBrush $App "Text"
    }
    if ($Recheck -or $null -eq $App.Prereqs -or $App.Prereqs.Source -ne $src) {
        # Reads files and asks vswhere (a quick, read-only lookup).
        $App.Prereqs = @{ Source = $src; Missing = @(Get-CompileMissing $src) }
    }
    $e.CompilePrereqs.ItemsSource = @(Get-PrereqRows $App.Prereqs.Missing $src)
    $e.CompileStart.IsEnabled = $App.Prereqs.Missing.Count -eq 0
    $profile = Get-CompileProfile $App
    if ($profile -eq "diag") { $e.ProfileNote.Text = "Diagnostics build (enables advanced logging)." }
    else { $e.ProfileNote.Text = "Optimized release build (standard logging)." }
    Update-CompileUse $App
    Update-PreloadView $App
    Update-ToolsConsole $App
}

function Get-SelectedToolCommand($App) {
    # ToolCommandPicker holds plain label strings; ToolByLabel maps to the catalog row.
    if (-not $App.El.ContainsKey("ToolCommandPicker")) { return $null }
    $label = [string]$App.El.ToolCommandPicker.SelectedItem
    if ($label -eq "" -or $null -eq $App.ToolByLabel) { return $null }
    if (-not $App.ToolByLabel.ContainsKey($label)) { return $null }
    $App.ToolByLabel[$label]
}

function Get-ToolCommandRows {
    # The tool commands larp documents (the CLI table of environment-variables.md), minus run (Launch
    # does that). Name = the subcommand, Args = what follows it in the table, Admin from the table;
    # a choice listed next to a number (nv-profile --mb 2048 or 1024) is one entry per choice.
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($c in @((Get-Reference).Catalog.Commands)) {
        $line = ([string]$c.command).Trim()
        $m = [regex]::Match($line, '^(?<name>[a-z][a-z0-9-]*)(\s+(?<args>.*))?$')
        if (-not $m.Success) { continue }
        $name = $m.Groups["name"].Value
        if ($name -eq "run") { continue }
        $argText = $m.Groups["args"].Value.Trim()
        $variants = New-Object System.Collections.Generic.List[string]
        $variants.Add($argText)
        foreach ($alt in @($c.alternatives)) {
            if ($argText -match '\d+\s*$' -and [string]$alt -match '^\d+$') { $variants.Add(($argText -replace '\d+\s*$', [string]$alt)) }
        }
        foreach ($v in $variants) {
            $label = if ($v -ne "") { "$name $v" } else { $name }
            if ([bool]$c.needsAdmin) { $label += " (admin)" }
            $rows.Add([pscustomobject]@{ name = $name; about = [string]$c.description; args = $v; admin = [bool]$c.needsAdmin; label = $label })
        }
    }
    $rows.ToArray()
}

function Update-ToolsConsole($App) {
    if (-not $App.El.ContainsKey("ToolCommandPicker")) { return }
    $cmds = @(Get-ToolCommandRows)
    $byLabel = @{}
    $labels = New-Object System.Collections.Generic.List[string]
    foreach ($cmd in $cmds) {
        $label = [string]$cmd.label
        $byLabel[$label] = [pscustomobject]@{
            Name = [string]$cmd.name; About = [string]$cmd.about; Args = [string]$cmd.args; Admin = [bool]$cmd.admin; Label = $label
        }
        [void]$labels.Add($label)
    }
    $App.ToolByLabel = $byLabel
    $App.Loading = $true
    try {
        $prev = [string]$App.El.ToolCommandPicker.SelectedItem
        $App.El.ToolCommandPicker.ClearValue([System.Windows.Controls.ItemsControl]::DisplayMemberPathProperty)
        $App.El.ToolCommandPicker.ItemsSource = @($labels)
        if ($prev -ne "" -and $byLabel.ContainsKey($prev)) {
            $App.El.ToolCommandPicker.SelectedItem = $prev
        } elseif ($labels.Count -gt 0) {
            $App.El.ToolCommandPicker.SelectedIndex = 0
        }
        Update-ToolAbout $App
    } finally { $App.Loading = $false }
}
function Update-ToolAbout($App) {
    if (-not $App.El.ContainsKey("ToolAbout")) { return }
    $item = Get-SelectedToolCommand $App
    if ($null -eq $item) { $App.El.ToolAbout.Text = ""; return }
    $admin = if ($item.Admin) { " Needs admin." } else { "" }
    $App.El.ToolAbout.Text = "$($item.About)$admin"
    if ($App.El.ContainsKey("ToolArgv")) {
        $exe = [string]$App.Settings.Exe
        if ($exe -eq "") { $exe = "rebar.exe" }
        $extra = ""
        if ($App.El.ContainsKey("ToolExtraArgs")) { $extra = [string]$App.El.ToolExtraArgs.Text }
        if ($extra.Trim() -eq "" -and [string]$item.Args -ne "") { $extra = [string]$item.Args }
        $line = Get-ToolCommandLine $exe $item.Name $extra
        $App.El.ToolArgv.Text = "Command ready"
        $App.El.ToolArgv.ToolTip = $line
    }
}

function Invoke-UiToolCommandPicked($App, $Control, $Info) {
    if ($App.Loading) { return }
    Update-ToolAbout $App
}

function Invoke-UiForwardWheelToParent($App, $Control, $Info) {
    # Nested ListBox eats the wheel even with scrollbars disabled; push it to the page ScrollViewer.
    if ($null -eq $Info) { return }
    $el = [System.Windows.Media.VisualTreeHelper]::GetParent($Control)
    $target = $null
    while ($null -ne $el) {
        if ($el -is [System.Windows.Controls.ScrollViewer]) {
            $target = $el
            if ($el.ScrollableHeight -gt 0) { break }
        }
        $el = [System.Windows.Media.VisualTreeHelper]::GetParent($el)
    }
    if ($null -eq $target) { return }
    $Info.Handled = $true
    $target.ScrollToVerticalOffset($target.VerticalOffset - ([double]$Info.Delta / 3.0))
}

function Invoke-UiToolRun($App, $Control, $Info) {
    $item = Get-SelectedToolCommand $App
    if ($null -eq $item) { Set-Status $App "Pick a tool command first." "warn"; return }
    $exe = [string]$App.Settings.Exe
    if ($exe -eq "" -or -not [IO.File]::Exists($exe)) {
        [void](Show-RebarDialog -Title "No build" -Kind "warn" -Message "Select a build on Play first.")
        return
    }
    $extra = ""
    if ($App.El.ContainsKey("ToolExtraArgs")) { $extra = [string]$App.El.ToolExtraArgs.Text }
    if ($extra.Trim() -eq "" -and [string]$item.Args -ne "") { $extra = [string]$item.Args }
    if ($App.El.ContainsKey("ToolArgv")) {
        $line = Get-ToolCommandLine $exe $item.Name $extra
        $App.El.ToolArgv.Text = "Command ready"
        $App.El.ToolArgv.ToolTip = $line
    }
    if ($item.Admin) {
        # The driver profile needs administrator rights: run it elevated in its own window.
        $line = Get-ToolCommandLine $exe $item.Name $extra
        if ($App.Headless) { $App.Opened.Add("elevated: $line"); return }
        $answer = Show-RebarDialog -Title "Admin command" -Kind "warn" -Buttons @("Run elevated", "Cancel") `
            -Message "$($item.Name) needs administrator rights. It runs in its own elevated window:`r`n$line"
        if ($answer -ne "Run elevated") { return }
        try {
            [void](Start-Process -FilePath "powershell.exe" -Verb RunAs -WindowStyle Normal -ArgumentList @("-NoProfile", "-NoExit", "-Command", "& $line"))
            Set-Status $App "$($item.Name) runs elevated in its own window." "info"
        } catch {
            Set-Status $App "The elevated start did not happen (cancelled?): $($_.Exception.Message)" "warn"
        }
        return
    }
    if ($App.El.ContainsKey("ToolOutput")) { $App.El.ToolOutput.Text = "Running..." }
    $r = Invoke-RebarToolCapture $exe $item.Name $extra 120000 (Get-GameEnvironment $App.Settings $App.Folders) (Get-RunWorkingDir $App.Settings $App.Folders)
    $tail = @()
    if ($r.TimedOut) { $tail += "TIMED OUT" }
    $tail += "exit $($r.ExitCode)"
    $tail += "--- stdout ---"
    $tail += $r.StdOut
    if ([string]$r.StdErr -ne "") { $tail += "--- stderr ---"; $tail += $r.StdErr }
    if ($App.El.ContainsKey("ToolOutput")) { $App.El.ToolOutput.Text = ($tail -join "`r`n") }
    if ($r.ExitCode -eq 0 -and -not $r.TimedOut) { Set-Status $App "$($item.Name) finished ok." "ok" }
    else { Set-Status $App "$($item.Name) exited $($r.ExitCode)." "warn" }
}
function Invoke-UiToolOpenCache($App, $Control, $Info) { Open-UiFolder $App ([string]$App.Folders.CacheDir) -Create -What "cache folder" }
function Invoke-UiToolOpenData($App, $Control, $Info) { Open-UiFolder $App ([string]$App.Folders.DataDir) -Create -What "data folder" }
function Invoke-UiToolOpenLogs($App, $Control, $Info) { Open-UiFolder $App (Get-RunsDir $App.Folders $App.Settings) -Create -What "logs folder" }

function Invoke-UiToolQuick($App, [string]$Command) {
    if (-not $App.El.ContainsKey("ToolCommandPicker") -or $null -eq $App.ToolByLabel) { return }
    foreach ($label in @($App.ToolByLabel.Keys)) {
        $item = $App.ToolByLabel[$label]
        if ([string]$item.Name -eq $Command) {
            $App.El.ToolCommandPicker.SelectedItem = $label
            if ($App.El.ContainsKey("ToolExtraArgs")) { $App.El.ToolExtraArgs.Text = [string]$item.Args }
            Invoke-UiToolRun $App $null $null
            return
        }
    }
    Set-Status $App "Command '$Command' not in catalog for this build." "warn"
}
function Invoke-UiRuntimeSdkRefresh($App, $Control, $Info) {
    Update-RuntimeSdkStatus $App -WithScript
    $n = @($App.RuntimeSdks.Missing).Count
    if ($n -eq 0) { Set-Status $App "Runtimes: all present." "ok" }
    else { Set-Status $App "Runtimes: $n missing (Fetch downloads them)." "warn" }
}


function Update-CompileUse($App) {
    $src = [string]$App.Folders.SourceDir
    $out = ""
    if ($src -ne "") { $out = Get-CompileOutput $src (Get-CompileProfile $App) }
    $App.El.CompileUse.IsEnabled = $out -ne "" -and [IO.File]::Exists($out)
    if ($App.El.CompileUse.IsEnabled) { $App.El.CompileUse.ToolTip = "Copy this build in and select it" }
    else { $App.El.CompileUse.ToolTip = "Available after the compile finishes" }
}

function Invoke-UiCompileRecheck($App, $Control, $Info) { Update-ToolsView $App -Recheck; Set-Status $App "Checked the compile prerequisites." "info" }

function Invoke-UiProfileChanged($App, $Control, $Info) {
    if ($App.Ready) {
        Update-SegmentPill $App "Profile" -Animate
        Update-ToolsView $App
    }
}

function Invoke-UiConsoleSegmentSized($App, $Control, $Info) { Update-SegmentPill $App "Console" -Snap }
function Invoke-UiProfileSegmentSized($App, $Control, $Info) { Update-SegmentPill $App "Profile" -Snap }
function Invoke-UiGamePageSegmentSized($App, $Control, $Info) { Update-SegmentPill $App "GamePage" -Snap }
function Invoke-UiGameTopicSegmentSized($App, $Control, $Info) { Update-SegmentPill $App "GameTopic" -Snap }

function Get-SegmentPillParts($App, [string]$Group) {
    $e = $App.El
    switch ($Group) {
        "Console" {
            if (-not ($e.ContainsKey("ConsoleSegmentHost") -and $e.ContainsKey("ConsoleSegmentPill"))) { return $null }
            $selected = if ($e.ConsoleS.IsChecked) { $e.ConsoleS } elseif ($e.ContainsKey("ConsolePro") -and $e.ConsolePro.IsChecked) { $e.ConsolePro } else { $e.ConsoleX }
            return @{ Host = $e.ConsoleSegmentHost; Pill = $e.ConsoleSegmentPill; Selected = $selected }
        }
        "Profile" {
            if (-not ($e.ContainsKey("ProfileSegmentHost") -and $e.ContainsKey("ProfileSegmentPill"))) { return $null }
            $selected = if ($e.ProfileRelease.IsChecked) { $e.ProfileRelease } else { $e.ProfileDiag }
            return @{ Host = $e.ProfileSegmentHost; Pill = $e.ProfileSegmentPill; Selected = $selected }
        }
        "GamePage" {
            if (-not ($e.ContainsKey("GamePageSegmentHost") -and $e.ContainsKey("GamePageSegmentPill"))) { return $null }
            $selected = $null
            if ($e.ContainsKey("GamePageSegmentButtons")) {
                foreach ($child in @($e.GamePageSegmentButtons.Children)) {
                    if ($child -is [System.Windows.Controls.RadioButton] -and $child.IsChecked) { $selected = $child; break }
                }
            }
            return @{ Host = $e.GamePageSegmentHost; Pill = $e.GamePageSegmentPill; Selected = $selected }
        }
        "GameTopic" {
            if (-not ($e.ContainsKey("GameTopicSegmentHost") -and $e.ContainsKey("GameTopicSegmentPill"))) { return $null }
            $selected = $null
            if ($e.ContainsKey("GameTopicSegmentButtons")) {
                foreach ($child in @($e.GameTopicSegmentButtons.Children)) {
                    if ($child -is [System.Windows.Controls.RadioButton] -and $child.IsChecked) { $selected = $child; break }
                }
            }
            return @{ Host = $e.GameTopicSegmentHost; Pill = $e.GameTopicSegmentPill; Selected = $selected }
        }
        "GamePreset" {
            if (-not ($e.ContainsKey("GamePresetSegmentHost") -and $e.ContainsKey("GamePresetSegmentPill"))) { return $null }
            $selected = $null
            if ($e.ContainsKey("GamePresetSegmentButtons")) {
                foreach ($child in @($e.GamePresetSegmentButtons.Children)) {
                    if ($child -is [System.Windows.Controls.RadioButton] -and $child.IsChecked) { $selected = $child; break }
                }
            }
            return @{ Host = $e.GamePresetSegmentHost; Pill = $e.GamePresetSegmentPill; Selected = $selected }
        }
        default {
            if ($Group -like "GameSetting:*") {
                $key = $Group.Substring("GameSetting:".Length)
                if (-not $App.GameF1Controls.ContainsKey($key)) { return $null }
                $c = $App.GameF1Controls[$key]
                if ([string]$c.Mode -ne "segment" -or $null -eq $c.SegmentHost -or $null -eq $c.SegmentPill) { return $null }
                $selected = $null
                if ($null -ne $c.SegmentButtons) {
                    foreach ($child in @($c.SegmentButtons.Children)) {
                        if ($child -is [System.Windows.Controls.RadioButton] -and $child.IsChecked) { $selected = $child; break }
                    }
                }
                return @{ Host = $c.SegmentHost; Pill = $c.SegmentPill; Selected = $selected }
            }
            return $null
        }
    }
}

function Update-SegmentPill($App, [string]$Group, [switch]$Animate, [switch]$Snap) {
    # Slides the shared Sunset pill under the selected Series X/S, diag/release, or Game Settings chip.
    $parts = Get-SegmentPillParts $App $Group
    if ($null -eq $parts) { return }
    $hostEl = $parts.Host
    $pill = $parts.Pill
    $selected = $parts.Selected
    if ($null -eq $selected) { return }
    $hostEl.UpdateLayout()
    $selected.UpdateLayout()
    $pill.UpdateLayout()
    if ($selected.ActualWidth -le 0 -or $hostEl.ActualWidth -le 0) { return }

    $origin = $selected.TranslatePoint((New-Object System.Windows.Point 0, 0), $hostEl)
    $x = [Math]::Max(0, [double]$origin.X)
    $w = [Math]::Max(1, [double]$selected.ActualWidth)
    $tx = $pill.RenderTransform
    # Style-shared Freezables are sealed; shimmer uses the same unfreeze pattern.
    if ($null -eq $tx -or $tx -isnot [System.Windows.Media.TranslateTransform] -or $tx.IsFrozen) {
        # Seed at the target X; snap path keeps it there, animate path needs a prior Width>1 pass.
        $tx = New-Object System.Windows.Media.TranslateTransform $x, 0
        $pill.RenderTransform = $tx
    }

    $xProp = [System.Windows.Media.TranslateTransform]::XProperty
    $wProp = [System.Windows.FrameworkElement]::WidthProperty
    # Prefer laid-out width; fall back to the Width we last set (ActualWidth can lag one pass).
    $pillW = [double]$pill.ActualWidth
    if ($pillW -le 1) {
        try { $pillW = [double]$pill.GetValue($wProp) } catch { $pillW = 1 }
    }
    # Slide whenever the pill is already placed and on screen, whoever changed the choice (a
    # click, Reset, Use recommended, Reload, a profile switch): never a jump. It snaps only when
    # it is placed for the first time, is not shown, or is already where it belongs.
    $curX = 0.0
    try { $curX = [double]$tx.X } catch { }
    $moves = [Math]::Abs($curX - $x) -gt 0.5 -or [Math]::Abs($pillW - $w) -gt 0.5
    $doAnimate = ($Animate -or ($hostEl.IsVisible -and $moves -and -not $Snap)) -and $App.Animate -and $pillW -gt 1
    if (-not $doAnimate) {
        Stop-UiAnimation $tx $xProp $x
        Stop-UiAnimation $pill $wProp $w
        return
    }
    Set-UiAnimation -Target $tx -Property $xProp -To $x -Ms 280 -Ease
    Set-UiAnimation -Target $pill -Property $wProp -To $w -Ms 280 -Ease
}

function Invoke-UiCompileStart($App, $Control, $Info) {
    $profile = Get-CompileProfile $App
    # Compile starts no rebar.exe, so a held lock only warns: it still competes for the PC.
    Update-LockState $App -Force
    if (@($App.HeldLocks).Count -gt 0) {
        $answer = Show-RebarDialog -Title "The PC is busy" -Kind "warn" -Buttons @("Compile anyway", "Cancel") `
            -Message "Another job holds a machine lock. Compiling now slows that job down and may change its results." `
            -Details ((@($App.HeldLocks) | ForEach-Object { "$($_.Path)  held by '$($_.Holder)'" }) -join "`r`n")
        if ($answer -ne "Compile anyway") { Set-Status $App "Compile not started: the PC is busy." "warn"; return }
    }
    if ($App.Headless) { $App.Opened.Add("compile: $profile"); return }
    $r = Start-Compile $App.Folders $profile
    if (@($r.Problems).Count -gt 0) {
        [void](Show-RebarDialog -Title "Compile cannot start" -Kind "warn" -Message "Rebar needs these first:" -Details (@($r.Problems) -join "`r`n"))
        Update-ToolsView $App -Recheck
        return
    }
    $App.Compile = @{ Process = $r.Process; Output = $r.Output; Profile = $profile }
    $App.El.CompileStatus.Text = "Compile is running. When it finishes, press Use this build."
    Set-Status $App "Compiling ($profile) in its own console." "run"
}

function Invoke-UiCompileUse($App, $Control, $Info) {
    $src = [string]$App.Folders.SourceDir
    $profile = Get-CompileProfile $App
    $App.El.CompileUse.IsEnabled = $false
    $App.El.CompileStatus.Text = "Copying the build..."
    [void](Start-UiJob $App "import" 'param($Src, $Profile, $Builds) Import-CompiledBuild $Src $Profile $Builds' @($src, $profile, (Get-RebarPaths $App.Folders).BuildsDir) "Complete-ImportBuild")
}

function Complete-ImportBuild($App, $Result, [string]$ErrorText) {
    Update-CompileUse $App
    if ($ErrorText -ne "" -or $null -eq $Result) {
        $App.El.CompileStatus.Text = "Use this build failed: $ErrorText"
        [void](Show-RebarDialog -Title "Use this build failed" -Kind "error" -Message $ErrorText)
        return
    }
    $App.Settings.Exe = $Result.Exe
    Save-AppSettings $App
    Update-BuildList $App $Result.Exe
    $what = "Copied to"
    if ($Result.Reused) { $what = "Already in" }
    $buildLabel = Get-RebarFriendlyName ([string]$Result.Name)
    $App.El.CompileStatus.Text = "$what $buildLabel. It is selected on Play."
    $App.El.CompileStatus.ToolTip = [string]$Result.Name
    Show-Page $App "Play"
    Set-Status $App "$what $buildLabel. It is not blocked yet: press Block network (admin)." "warn"
}

function Update-PrepareModeUi($App) {
    $e = $App.El
    if (-not $e.ContainsKey("PrepareModePicker")) { return }
    $wasLoading = $App.Loading
    $App.Loading = $true
    try {
        if ($e.PrepareModePicker.Items.Count -eq 0) {
            $labels = @{ full = "Full"; balanced = "Balanced"; fast = "Fast" }
            $tips = @{
                full     = "Full: translate and precompile all pipelines (longest upfront, minimal stutter)"
                balanced = "Balanced: translate shaders and key pipelines (recommended)"
                fast     = "Fast: quick shader translation pass only"
            }
            foreach ($m in @(Get-PrepareModes)) {
                $id = [string]$m
                $item = New-Object System.Windows.Controls.ComboBoxItem
                $item.Content = if ($labels.ContainsKey($id)) { $labels[$id] } else { $id }
                $item.Tag = $id
                $item.ToolTip = if ($tips.ContainsKey($id)) { $tips[$id] } else { $id }
                [void]$e.PrepareModePicker.Items.Add($item)
            }
        }
        $cur = if ($App.Settings.Contains("PrepareMode") -and [string]$App.Settings.PrepareMode -ne "") { [string]$App.Settings.PrepareMode } else { "balanced" }
        foreach ($item in @($e.PrepareModePicker.Items)) { if ([string]$item.Tag -ceq $cur) { $e.PrepareModePicker.SelectedItem = $item; break } }
        if ($null -eq $e.PrepareModePicker.SelectedItem -and $e.PrepareModePicker.Items.Count -gt 0) { $e.PrepareModePicker.SelectedIndex = 1 }
        if ($e.ContainsKey("PrepareShadersStart")) {
            $exeOk = [string]$App.Settings.Exe -ne "" -and [IO.File]::Exists([string]$App.Settings.Exe)
            $gameOk = [string]$App.Folders.GameDir -ne "" -and [IO.Directory]::Exists([string]$App.Folders.GameDir)
            $e.PrepareShadersStart.IsEnabled = $exeOk -and $gameOk
        }
    } finally { $App.Loading = $wasLoading }
}

function Invoke-UiPrepareModePicked($App, $Control, $Info) {
    if ($App.Loading) { return }
    $item = $App.El.PrepareModePicker.SelectedItem
    if ($null -eq $item) { return }
    $App.Settings.PrepareMode = [string]$item.Tag
    Save-AppSettings $App
    Set-Status $App "Shader preparation mode set to $([string]$item.Content)." "ok"
}

function Invoke-UiPrepareShadersStart($App, $Control, $Info) {
    $exe = [string]$App.Settings.Exe
    $gameDir = [string]$App.Folders.GameDir
    if ($exe -eq "" -or -not [IO.File]::Exists($exe)) { Set-Status $App "Select a build on Play first." "warn"; return }
    if ($gameDir -eq "" -or -not [IO.Directory]::Exists($gameDir)) { Set-Status $App "Select the game folder first." "warn"; return }
    $mode = if ($App.Settings.Contains("PrepareMode") -and [string]$App.Settings.PrepareMode -ne "") { [string]$App.Settings.PrepareMode } else { "balanced" }
    $console = if ($App.Settings.Contains("Console") -and [string]$App.Settings.Console -ne "") { [string]$App.Settings.Console } else { "series-s" }
    $argLine = Get-PrepareShadersArguments $gameDir $mode $console
    if ($App.Headless) { $App.Opened.Add("prepare-shaders: $argLine"); Set-Status $App "Prepared shaders ($mode)." "ok"; return }
    try {
        Start-Process -FilePath $exe -ArgumentList $argLine -WorkingDirectory ([IO.Path]::GetDirectoryName($exe)) | Out-Null
        Set-Status $App "Shader preparation started." "ok"
    } catch { Set-Status $App "Could not start prepare-shaders: $($_.Exception.Message)" "bad" }
}

function Update-PreloadView($App) {
    Update-PrepareModeUi $App
    $e = $App.El
    $exe = [string]$App.Settings.Exe
    $marker = Read-PreloadMarker (Get-PreloadMarkerPath $App.Folders)
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($b in @($App.Builds)) {
        $sha = Get-CachedSha256 $b.Exe $App.HashCache
        $state = "hashing..."; $done = $false
        if ($sha -ne "") {
            $d = Get-PreloadDone $marker $sha
            if ($d.Done) { $state = "Done for this build"; $done = $true } else { $state = "not yet" }
        }
        $rows.Add([pscustomobject]@{ Name = $b.Name; Exe = $b.Exe; State = $state; Done = $done })
    }
    $e.PreloadBuilds.ItemsSource = $rows.ToArray()
    $mine = @($rows | Where-Object { $_.Exe -eq $exe })
    if ($mine.Count -eq 0) {
        $e.PreloadBuild.Text = "no build selected"
        $e.PreloadStateText.Text = "-"
        $e.PreloadStart.IsEnabled = $false
    } else {
        $e.PreloadBuild.Text = $mine[0].Name
        $e.PreloadStateText.Text = $mine[0].State
        if ($mine[0].Done) {
            $e.PreloadState.Background = Get-UiBrush $App "OkSoft"; $e.PreloadState.BorderBrush = Get-UiBrush $App "Ok"; $e.PreloadStateText.Foreground = Get-UiBrush $App "Ok"
            $e.PreloadStartText.Text = "Run again"
        } else {
            $e.PreloadState.Background = Get-UiBrush $App "Surface2"; $e.PreloadState.BorderBrush = Get-UiBrush $App "Line"; $e.PreloadStateText.Foreground = Get-UiBrush $App "Muted"
            $e.PreloadStartText.Text = "Preload pipelines"
        }
        $running = $null -ne $App.Run -and $App.Run.Started -and -not $App.Run.Completed
        $contained = $null -ne $App.Containment -and $App.Containment.Contained
        $e.PreloadStart.IsEnabled = -not $App.PreloadRunning -and -not $running -and $contained -and @($App.HeldLocks).Count -eq 0 -and $mine[0].State -ne "hashing..."
    }
    $foreign = @($App.HeldLocks | Where-Object { -not $_.Mine })
    if ($foreign.Count -gt 0 -and -not $App.PreloadRunning) {
        $e.PreloadStatus.Text = "The PC is busy. Preload waits until the lock is gone."
        $e.PreloadStatus.ToolTip = "$($foreign[0].Path) is held by '$($foreign[0].Holder)'."
    } elseif ($null -ne $App.Containment -and -not $App.Containment.Contained -and $mine.Count -gt 0) {
        $e.PreloadStatus.Text = "This build is not contained yet: preload runs only a build cut off from the network (Block network on Play)."
    } elseif (-not $App.PreloadRunning) {
        $e.PreloadStatus.Text = ""
    }
    Update-ShaderStatus $App
}

function Show-WarmupOverlay($App, [string]$BuildName) {
    $e = $App.El
    if (-not $e.ContainsKey("WarmupHost")) { return }
    if ($e.ContainsKey("WarmupBuild")) { $e.WarmupBuild.Text = $BuildName }
    if ($e.ContainsKey("WarmupStep")) { $e.WarmupStep.Text = "Preloading pipelines..." }
    if ($e.ContainsKey("WarmupBar")) { $e.WarmupBar.IsIndeterminate = $true; $e.WarmupBar.Minimum = 0; $e.WarmupBar.Maximum = 100; $e.WarmupBar.Value = 0 }
    if ($e.ContainsKey("WarmupDetail")) { $e.WarmupDetail.Text = "Starting preload" }
    if ($e.ContainsKey("WarmupElapsed")) { $e.WarmupElapsed.Text = "0:00:00" }
    $e.WarmupHost.Visibility = "Visible"
}

function Hide-WarmupOverlay($App) {
    if ($App.El.ContainsKey("WarmupHost")) { $App.El.WarmupHost.Visibility = "Collapsed" }
}

function Start-UiWarmup($App, [switch]$LaunchAfter) {
    Read-PlayView $App
    Read-SwitchGrid $App
    $exe = [string]$App.Settings.Exe
    if ((Get-CachedSha256 $exe $App.HashCache) -eq "") { Set-Status $App "Wait until the build is hashed." "warn"; return $false }
    if ($App.Headless) { $App.Opened.Add("preload: $exe"); return $true }
    $session = Start-WarmupSession (Copy-RebarSettings $App.Settings) $App.Folders $App.HashCache
    if (@($session.Problems).Count -gt 0) {
        [void](Show-RebarDialog -Title "Preload cannot start" -Kind "warn" -Message "Not started:" -Details (@($session.Problems) -join "`r`n"))
        Update-Containment $App
        return $false
    }
    $App.Warmup = $session
    $App.LaunchAfterWarmup = [bool]$LaunchAfter
    $App.PreloadRunning = $true
    $App.LockKey = $null   # rebar.lock is ours now
    $buildName = [IO.Path]::GetFileName([IO.Path]::GetDirectoryName($exe))
    $picked = @($App.Builds | Where-Object { [string]::Equals($_.Exe, $exe, [StringComparison]::OrdinalIgnoreCase) })
    if ($picked.Count -gt 0) { $buildName = [string]$picked[0].Name }
    Show-WarmupOverlay $App $buildName
    $App.El.PreloadProgress.Value = 1
    Set-Shimmer $App.El.PreloadProgress $true 900
    $App.El.PreloadStatus.Text = "Preloading pipelines..."
    Set-Status $App "Preloading pipelines for $buildName." "run"
    Update-PreloadView $App
    Update-ReadyState $App
    $true
}

function Update-WarmupUi($App) {
    $w = $App.Warmup
    if ($null -eq $w) { return }
    Update-WarmupSession $w
    $e = $App.El
    if ($e.ContainsKey("WarmupElapsed") -and $null -ne $w.Clock) { $e.WarmupElapsed.Text = Format-Elapsed $w.Clock.Elapsed }
    if ($e.ContainsKey("WarmupStep")) { $e.WarmupStep.Text = "Preloading pipelines..." }
    if ($null -ne $w.LastProgress) {
        if ($e.ContainsKey("WarmupDetail")) { $e.WarmupDetail.Text = $w.LastProgress.Text }
        if ($e.ContainsKey("WarmupBar")) {
            if ($w.LastProgress.Total -gt 0) {
                $e.WarmupBar.IsIndeterminate = $false
                $e.WarmupBar.Maximum = $w.LastProgress.Total
                $e.WarmupBar.Value = [Math]::Min($w.LastProgress.Done, $w.LastProgress.Total)
            } else {
                $e.WarmupBar.IsIndeterminate = $true
            }
        }
    }
    if (-not $w.Completed) { return }

    $launchAfter = $App.LaunchAfterWarmup
    $App.Warmup = $null
    $App.LaunchAfterWarmup = $false
    $App.PreloadRunning = $false
    Hide-WarmupOverlay $App
    Set-Shimmer $App.El.PreloadProgress $false
    Update-LockState $App -Force
    Update-PreloadView $App
    Update-ShaderStatus $App
    Update-ReadyState $App

    if ($w.Succeeded) {
        $App.El.PreloadProgress.Value = 1
        $App.El.PreloadStatus.Text = "Done for this build."
        Set-Status $App "Pipelines preloaded for this build." "ok"
        if ($launchAfter) { Invoke-StartRun $App }
    } elseif (-not $w.Cancelled) {
        $errMsg = [string]$w.Error
        if ($errMsg -match '-1073741515') {
            $errMsg += "`r`n`r`nExit code -1073741515 (0xC0000135) means Windows could not find a required DLL.`r`n- Make sure your selected Build is rebar.exe, NOT game_scarlett_master.exe.`r`n- Check that all DLLs shipped alongside the build exe are still in the same folder.`r`n- Install the latest Microsoft Visual C++ Redistributable (x64) if missing."
        }
        $App.El.PreloadProgress.Value = 0
        $App.El.PreloadStatus.Text = "Preload failed: $($w.Error)"
        Set-Status $App "Pipeline preload failed: $($w.Error)" "warn"
        [void](Show-RebarDialog -Title "Pipeline preload failed" -Kind "warn" -Message $errMsg)
    }
}

function Invoke-UiWarmupCancel($App, $Control, $Info) {
    if ($null -ne $App.Warmup) {
        Stop-WarmupSession $App.Warmup
        $App.Warmup = $null
    }
    $App.LaunchAfterWarmup = $false
    $App.PreloadRunning = $false
    Hide-WarmupOverlay $App
    Set-Shimmer $App.El.PreloadProgress $false
    $App.El.PreloadProgress.Value = 0
    $App.El.PreloadStatus.Text = "Preload cancelled."
    Update-LockState $App -Force
    Update-PreloadView $App
    Update-ShaderStatus $App
    Update-ReadyState $App
    Set-Status $App "Pipeline preload cancelled." "warn"
}

function Invoke-UiPreloadStart($App, $Control, $Info) {
    [void](Start-UiWarmup $App)
}

function Update-PreloadJob($App) {
    if (-not $App.PreloadRunning -or $null -eq $App.Preload) { return }
    $u = Update-Preload $App.Preload
    if ($u.Running) { return }
    $u = Update-Preload $App.Preload
    $App.PreloadRunning = $false
    Update-LockState $App -Force   # rebar.lock is let go
    Set-Shimmer $App.El.PreloadProgress $false
    if ($u.Done.Done) { $App.El.PreloadStatus.Text = "Done for this build."; Set-Status $App "Preload done for this build." "ok" }
    else { $App.El.PreloadStatus.Text = "The preload window closed before it finished."; Set-Status $App "Preload did not finish." "warn"; $App.El.PreloadProgress.Value = 0 }
    Update-PreloadView $App
}
# ---------------------------------------------------------------- Logs

function Get-RunLabel([string]$Name) {
    # 20261128-101500-play reads as the time people recognize. The folder name stays on the tooltip.
    $raw = [string]$Name
    if ($raw -match '^(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})(\d{2})(?:-(.+))?$') {
        $when = "$($Matches[1])-$($Matches[2])-$($Matches[3]) $($Matches[4]):$($Matches[5])"
        $kind = [string]$Matches[7]
        if ($kind -eq "") { return $when }
        return "$when  $(Get-Dot)  $(Get-RebarFriendlyName $kind)"
    }
    if ($raw -eq "") { return "No run yet" }
    Get-RebarFriendlyName $raw
}

function Set-UiRunCaption($App, [string]$Name) {
    if ($null -eq $App -or -not $App.El.ContainsKey("RunName")) { return }
    $raw = [string]$Name
    if ($raw -eq "") {
        $App.El.RunName.Text = "No run yet"
        $App.El.RunName.ToolTip = $null
        return
    }
    $App.El.RunName.Text = Get-RunLabel $raw
    $App.El.RunName.ToolTip = $raw
}

function Get-UiSwitchLabel([string]$Name) {
    $key = ([string]$Name).Trim()
    if ($key -eq "") { return "" }
    $names = Get-SwitchRowNames
    if ($names.ContainsKey($key)) { return [string]$names[$key] }
    if ($key.StartsWith("REBAR_")) { return (Format-SwitchLabel $key) }
    $key
}

function Update-SwitchGridLabels($App) {
    if ($null -eq $App.SwitchTable -or -not $App.SwitchTable.Columns.Contains("Label")) { return }
    $was = [bool]$App.Loading
    $App.Loading = $true
    try {
        foreach ($r in $App.SwitchTable.Rows) {
            if ($r.RowState -eq [System.Data.DataRowState]::Deleted -or $r.RowState -eq [System.Data.DataRowState]::Detached) { continue }
            $want = Get-UiSwitchLabel ([string]$r["Name"])
            if ([string]$r["Label"] -ne $want) { $r["Label"] = $want }
        }
    } finally { $App.Loading = $was }
}

function Get-RunRows([string]$RunsDir) {
    # Every run folder, newest first, with what its result.json says.
    if (-not [IO.Directory]::Exists($RunsDir)) { return @() }
    $dot = Get-Dot
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($dir in @([IO.Directory]::GetDirectories($RunsDir) | Sort-Object -Descending | Select-Object -First 300)) {
        $name = [IO.Path]::GetFileName($dir)
        $when = $name
        if ($name -match '^(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})(\d{2})') { $when = "$($Matches[1])-$($Matches[2])-$($Matches[3]) $($Matches[4]):$($Matches[5])" }
        $stop = "no result"; $summary = "$when  $dot  still running, or ended without a result"; $good = $true
        $resultPath = [IO.Path]::Combine($dir, "result.json")
        if ([IO.File]::Exists($resultPath)) {
            try {
                $j = Read-JsonFile $resultPath
                $p = $j.PSObject.Properties
                $get = { param($k) if ($null -ne $p[$k]) { $p[$k].Value } else { $null } }
                $stop = [string](& $get "stop")
                $parts = @($when)
                $secs = & $get "seconds"
                if ($null -ne $secs) { $parts += Format-Elapsed ([TimeSpan]::FromSeconds([double]$secs)) }
                $peak = & $get "peak_private_gb"
                if ($null -ne $peak) { $parts += "peak {0:N1} GB" -f [double]$peak }
                $console = [string](& $get "console")
                if ($console -ne "") {
                    if ($console -like "series-?") { $console = "Series " + $console.Substring(7).ToUpperInvariant() }
                    $profileId = [string](& $get "preset")
                    if ($profileId -ne "") { $parts += "$console, $profileId" } else { $parts += $console }
                }
                $code = & $get "exit_code"
                if ($stop -like "memory guard*" -or ($stop -eq "exited" -and $null -ne $code -and [int]$code -ne 0)) { $good = $false }
                if ($null -ne $code) { $parts += "exit $code" }
                $summary = $parts -join "  $dot  "
            } catch {
                $stop = "unreadable"; $summary = "$when  $dot  the run result could not be read"; $good = $false
            }
        }
        if ($stop -eq "") { $stop = "?" }
        $rows.Add([pscustomobject]@{ Name = $name; Label = (Get-RunLabel $name); Dir = $dir; Stop = $stop; Summary = $summary; Good = $good })
    }
    $rows.ToArray()
}

function Update-LogsDirBox($App) {
    $e = $App.El
    if (-not $e.ContainsKey("LogsDirBox")) { return }
    $suggested = Get-SuggestedLogsDir $App.Folders $App.Settings
    $wasLoading = $App.Loading
    $App.Loading = $true
    try { Set-UiFolderBox $App $e.LogsDirBox $suggested } finally { $App.Loading = $wasLoading }
    if ($e.ContainsKey("LogsDirSave") -and [string]$App.Settings.LogsDir -eq "") {
        Set-SaveButtonState $App $e.LogsDirSave "idle"
    }
}

function Invoke-UiLogsDirTextChanged($App, $Control, $Info) {
    if ($App.Loading) { return }
    if ($App.El.ContainsKey("LogsDirSave")) { Set-SaveButtonState $App $App.El.LogsDirSave "idle" }
    if ($App.El.ContainsKey("LogsDirStatus")) {
        $App.El.LogsDirStatus.Text = ""
        $App.El.LogsDirStatus.Visibility = "Collapsed"
    }
}

function Invoke-UiLogsDirBrowse($App, $Control, $Info) {
    if ($App.Headless) { return }
    $e = $App.El
    $pick = New-Object System.Windows.Forms.FolderBrowserDialog
    try {
        $pick.Description = "Select folder for saved run logs"
        $pick.ShowNewFolderButton = $true
        $cur = if ($e.ContainsKey("LogsDirBox")) { Get-UiFolderBoxPath $App $e.LogsDirBox } else { "" }
        if ($cur -ne "" -and [IO.Directory]::Exists($cur)) { $pick.SelectedPath = $cur }
        elseif ([IO.Directory]::Exists([string]$App.Folders.GameDir)) { $pick.SelectedPath = [string]$App.Folders.GameDir }
        if ($pick.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK -and $e.ContainsKey("LogsDirBox")) {
            $e.LogsDirBox.Text = $pick.SelectedPath
            if ($e.ContainsKey("LogsDirSave")) { Set-SaveButtonState $App $e.LogsDirSave "idle" }
        }
    } finally { $pick.Dispose() }
}

function Invoke-UiSaveLogsDir($App, $Control = $null, $Info = $null) {
    $e = $App.El
    $dir = if ($e.ContainsKey("LogsDirBox")) { Get-UiFolderBoxPath $App $e.LogsDirBox } else { "" }
    if ($dir -eq "" -or -not (Test-FullFolderPath $dir)) {
        if ($e.ContainsKey("LogsDirSave")) { Set-SaveButtonState $App $e.LogsDirSave "error" }
        if ($e.ContainsKey("LogsDirStatus")) {
            $e.LogsDirStatus.Text = "Enter a full path on a drive (like D:\Game Files\logs)."
            $e.LogsDirStatus.Foreground = Get-UiBrush $App "Bad"
            $e.LogsDirStatus.Visibility = "Visible"
        }
        return $false
    }
    $prev = [string]$App.Settings.LogsDir
    try {
        [void][IO.Directory]::CreateDirectory($dir)
        [void][IO.Directory]::CreateDirectory([string]$App.Folders.Root)
        $App.Settings.LogsDir = $dir
        Save-RebarSettings $App.Settings (Get-RebarPaths $App.Folders).SettingsPath
    } catch {
        $App.Settings.LogsDir = $prev
        if ($e.ContainsKey("LogsDirSave")) { Set-SaveButtonState $App $e.LogsDirSave "error" }
        if ($e.ContainsKey("LogsDirStatus")) {
            $e.LogsDirStatus.Text = "Could not save logs folder: $($_.Exception.Message)"
            $e.LogsDirStatus.Foreground = Get-UiBrush $App "Bad"
            $e.LogsDirStatus.Visibility = "Visible"
        }
        return $false
    }
    if ($e.ContainsKey("LogsDirBox")) {
        $wasLoading = $App.Loading
        $App.Loading = $true
        try { Set-UiFolderBox $App $e.LogsDirBox $dir } finally { $App.Loading = $wasLoading }
    }
    if ($e.ContainsKey("LogsDirSave")) { Set-SaveButtonState $App $e.LogsDirSave "ok" }
    if ($e.ContainsKey("LogsDirStatus")) {
        $e.LogsDirStatus.Text = "Saved"
        $e.LogsDirStatus.ToolTip = $dir
        $e.LogsDirStatus.Foreground = Get-UiBrush $App "Ok"
        $e.LogsDirStatus.Visibility = "Visible"
    }
    Update-LogsView $App
    Set-Status $App "Logs folder saved." "ok"
    $true
}

function Update-LogsView($App) {
    $e = $App.El
    $wasLoading = $App.Loading
    $App.Loading = $true
    try {
        $e.KeepLogs.IsChecked = [bool]$App.Settings.KeepLogs
        if ($e.ContainsKey("PlayKeepLogs")) { $e.PlayKeepLogs.IsChecked = [bool]$App.Settings.KeepLogs }
    } finally { $App.Loading = $wasLoading }
    $e.RunsEmptyText.Text = Get-NoRunLogsText ([bool]$App.Settings.KeepLogs)
    $keep = $null
    if ($null -ne $e.RunsList.SelectedItem) { $keep = $e.RunsList.SelectedItem.Dir }
    $rows = @(Get-RunRows (Get-RunsDir $App.Folders $App.Settings))
    $e.RunsList.ItemsSource = $rows
    if ($rows.Count -eq 0) { $e.RunsEmpty.Visibility = "Visible" } else { $e.RunsEmpty.Visibility = "Collapsed" }
    $pick = $null
    foreach ($r in $rows) { if ($r.Dir -eq $keep) { $pick = $r } }
    if ($null -eq $pick -and $rows.Count -gt 0) { $pick = $rows[0] }
    $e.RunsList.SelectedItem = $pick
    $any = $rows.Count -gt 0
    $dumping = @($App.Jobs.ToArray() | Where-Object { $_.Name -eq "bundle" }).Count -gt 0
    foreach ($b in "RunsOpen", "RunsOpenLog", "RunsOpenLast") { $e[$b].IsEnabled = $any }
    # Usable without runs too, so pressing it says plainly why there is nothing to pack.
    $e.DumpLogs.IsEnabled = -not $dumping
}

function Set-KeepLogs($App, [bool]$On) {
    # Save run logs: off by default. Syncs PlayKeepLogs and KeepLogs without recursion and
    # updates Advanced logging, Log level and Evidence enablement across Play, Logs, Settings.
    $App.Settings.KeepLogs = $On
    $wasLoading = $App.Loading
    $App.Loading = $true
    try {
        $App.El.KeepLogs.IsChecked = $On
        if ($App.El.ContainsKey("PlayKeepLogs")) { $App.El.PlayKeepLogs.IsChecked = $On }
    } finally { $App.Loading = $wasLoading }
    Save-AppSettings $App
    # A game that runs without logs: its output since the start goes to a run folder now.
    $opened = ""; $openError = ""
    if ($On -and $null -ne $App.Run -and $App.Run.Started -and -not $App.Run.Completed -and $App.Run.Dir -eq "") {
        try { $opened = Open-RunLogs $App.Run (Get-RunsDir $App.Folders $App.Settings) }
        catch { $openError = $_.Exception.Message }
        if ($opened -ne "") { Set-UiRunCaption $App ([string]$App.Run.Name) }
    }
    Update-PlayDerived $App
    Set-SettingsView $App
    Update-LogsView $App
    if ($openError -ne "") { Set-Status $App "Run logs on for the next launch; this run's could not be saved: $openError" "warn" }
    elseif ($opened -ne "") {
        $level = ""
        if ($null -ne $App.Run.Environment -and $App.Run.Environment.Contains("REBAR_LOG")) { $level = [string]$App.Run.Environment["REBAR_LOG"] }
        $tail = ""
        if ($level -eq "warn") { $tail = " It started with logs off, so it logs warnings only: relaunch for the full log." }
        Set-Status $App "Run logs on: this run's log is saved from its start to $opened.$tail" "info"
    }
    elseif ($App.Settings.KeepLogs) { Set-Status $App "Run logs on for the next launch." "info" }
    else { Set-Status $App "Run logs off: the next launch saves no logs. Save backups still run from Settings." "info" }
}

function Invoke-UiKeepLogsChanged($App, $Control, $Info) {
    if ($App.Loading) { return }
    Set-KeepLogs $App ([bool]$App.El.KeepLogs.IsChecked)
}

function Invoke-UiPlayKeepLogsChanged($App, $Control, $Info) {
    if ($App.Loading) { return }
    Set-KeepLogs $App ([bool]$App.El.PlayKeepLogs.IsChecked)
}

function Show-NoRunLogs($App) {
    [void](Show-RebarDialog -Title "No logs saved" -Message (Get-NoRunLogsText ([bool]$App.Settings.KeepLogs)) -Kind "info")
}

function Get-SelectedRunDir($App) {
    $item = $App.El.RunsList.SelectedItem
    if ($null -ne $item) { return [string]$item.Dir }
    Get-LastRunDir (Get-RunsDir $App.Folders $App.Settings)
}

function Invoke-UiRunsOpen($App, $Control, $Info) { Open-UiFolder $App (Get-SelectedRunDir $App) -What "run folder" }
function Invoke-UiRunsOpenLog($App, $Control, $Info) {
    $dir = Get-SelectedRunDir $App
    if ($dir -eq "") { return }
    Open-UiTextFile $App ([IO.Path]::Combine($dir, "game.log"))
}
function Invoke-UiRunsOpenLast($App, $Control, $Info) {
    $dir = Get-LastRunDir (Get-RunsDir $App.Folders $App.Settings)
    if ($dir -eq "") { Show-NoRunLogs $App; return }
    Open-UiTextFile $App ([IO.Path]::Combine($dir, "game.log"))
}
function Invoke-UiRunsOpenFolder($App, $Control, $Info) { Open-UiFolder $App (Get-RunsDir $App.Folders $App.Settings) -Create -What "runs folder" }
function Invoke-UiOpenBuilds($App, $Control, $Info) { Open-UiFolder $App (Get-RebarPaths $App.Folders).BuildsDir -Create -What "builds folder" }
function Invoke-UiRunsRefresh($App, $Control, $Info) { Update-LogsView $App }
function Invoke-UiBackupsOpen($App, $Control, $Info) { Open-UiFolder $App (Get-RebarPaths $App.Folders).BackupsDir -Create -What "backups folder" }

function Get-BundlePreviewText($Preview) {
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("Goes in:")
    foreach ($f in $Preview.Files) {
        $size = "generated"
        if ($f.Kind -ne "generated") { $size = Format-Bytes $f.Bytes }
        $note = ""
        if ([string]$f.Note -ne "") { $note = "  ($($f.Note))" }
        $lines.Add(("  {0,-22} {1,10}{2}" -f $f.Name, $size, $note))
    }
    $lines.Add("  MANIFEST.txt             what went in and what was redacted")
    if (@($Preview.Excluded).Count -gt 0) {
        $lines.Add("")
        $lines.Add("Left out:")
        foreach ($x in $Preview.Excluded) { $lines.Add("  $($x.Name): $($x.Reason)") }
    }
    $lines.Add("")
    foreach ($n in $Preview.Notes) { $lines.Add($n) }
    $lines -join "`r`n"
}

function Invoke-UiDumpLogs($App, $Control, $Info) {
    # Preview first (sizes only), confirm, then write the zip off the UI thread.
    $dir = Get-SelectedRunDir $App
    if ($dir -eq "") { Show-NoRunLogs $App; return }
    $shots = [bool]$App.El.DumpShots.IsChecked
    $preview = Get-LogBundlePreview -RunDir $dir -Folders $App.Folders -IncludeScreenshots:$shots -DestinationDir $App.BundleDir
    $answer = Show-RebarDialog -Title "Dump the logs of $($preview.RunName)?" -Kind "question" -Buttons @("Write zip", "Cancel") `
        -Message ("Writes {0} (about {1} uncompressed) locally." -f $preview.ZipPath, (Format-Bytes $preview.TotalBytes)) `
        -Details (Get-BundlePreviewText $preview)
    if ($answer -ne "Write zip") { return }
    $summary = ""
    if ($null -ne $App.CheckResult) { $summary = Get-GameCheckSummary $App.CheckResult }
    $App.El.DumpProgress.Visibility = "Visible"
    $App.El.DumpProgress.Value = 1
    Set-Shimmer $App.El.DumpProgress $true 900
    $App.El.DumpStatus.Text = "Writing the log zip"
    $App.El.DumpStatus.ToolTip = [string]$preview.ZipPath
    $App.El.DumpLogs.IsEnabled = $false
    $script = 'param($RunDir, $Folders, $Shots, $Dest, $Summary) Write-LogBundle -RunDir $RunDir -Folders $Folders -IncludeScreenshots:$Shots -DestinationDir $Dest -GameCheckSummary $Summary'
    [void](Start-UiJob $App "bundle" $script @($dir, $App.Folders, $shots, $App.BundleDir, $summary) "Complete-DumpLogs")
}

function Complete-DumpLogs($App, $Result, [string]$ErrorText) {
    Set-Shimmer $App.El.DumpProgress $false
    $App.El.DumpProgress.Visibility = "Collapsed"
    $App.El.DumpLogs.IsEnabled = $true
    if ($ErrorText -ne "" -or $null -eq $Result) {
        $App.El.DumpStatus.Text = "Dump logs failed: $ErrorText"
        [void](Show-RebarDialog -Title "Dump logs failed" -Kind "error" -Message $ErrorText)
        return
    }
    $App.LastBundle = $Result.Path
    $t = $Result.Redacted
    $App.El.DumpStatus.Text = "Log zip ready  $(Get-Dot)  $(@($Result.Files).Count) files"
    $App.El.DumpStatus.ToolTip = [string]$Result.Path
    $App.El.DumpStatus.Foreground = Get-UiBrush $App "Ok"
    Set-Status $App "Logs saved." "ok"
    if (-not $App.Headless) { Show-LogBundle -ZipPath $Result.Path }
}

# ---------------------------------------------------------------- Settings

function Update-LiveTelemetry($App) {
    # Elapsed + FPS on Play and Logs while a run is active.
    $r = $App.Run
    $e = $App.El
    $running = $null -ne $r -and $r.Started -and -not $r.Completed
    $elapsed = "0:00:00"
    if ($running -and $null -ne $r.Clock) { $elapsed = Format-Elapsed $r.Clock.Elapsed }
    if ($e.ContainsKey("LogsLiveElapsed")) { $e.LogsLiveElapsed.Text = $elapsed }
    if ($e.ContainsKey("LogsLiveFps")) {
        if ($running -and [string]$r.Fps -match '^([0-9.]+) fps') { $e.LogsLiveFps.Text = "$($Matches[1]) FPS" }
        elseif ($running) { $e.LogsLiveFps.Text = "-" }
        else { $e.LogsLiveFps.Text = "-" }
    }
    if ($e.ContainsKey("LogsLiveNote")) {
        if (-not $running) { $e.LogsLiveNote.Text = "no run" }
        elseif ([string]$r.Fps -match '^([0-9.]+) fps, ([0-9.]+) ms/frame$') { $e.LogsLiveNote.Text = "$($Matches[2]) ms/frame" }
        else { $e.LogsLiveNote.Text = "waiting for the log" }
    }
}

function Get-PcSetupStatusBrush($App, [string]$Status) {
    switch ($Status) {
        "ok" { Get-UiBrush $App "Ok" }
        "warn" { Get-UiBrush $App "Orange" }
        "bad" { Get-UiBrush $App "Bad" }
        default { Get-UiBrush $App "Muted" }
    }
}

function Render-PcSetupChecks($App, $Checks) {
    if (-not $App.El.ContainsKey("SetupCheckRows")) { return }
    $rowsHost = $App.El.SetupCheckRows
    $rowsHost.Children.Clear()
    $list = @($Checks)
    $App.PcSetupChecks = $list
    if ($list.Count -eq 0) {
        $tb = New-Object System.Windows.Controls.TextBlock
        $tb.Text = if ([bool]$App.PcSetupLoading) { "Checking your PC setup..." } else { "No checks available." }
        $tb.Foreground = Get-UiBrush $App "Muted"
        $tb.Margin = New-Object System.Windows.Thickness 0, 4, 0, 8
        [void]$rowsHost.Children.Add($tb)
        return
    }
    foreach ($c in $list) {
        $row = New-Object System.Windows.Controls.Border
        $row.Background = Get-UiBrush $App "Field"
        $row.BorderBrush = Get-PcSetupStatusBrush $App ([string]$c.Status)
        $row.BorderThickness = New-Object System.Windows.Thickness 1
        $row.CornerRadius = New-Object System.Windows.CornerRadius 8
        $row.Padding = New-Object System.Windows.Thickness 12, 10, 12, 10
        $row.Margin = New-Object System.Windows.Thickness 0, 0, 0, 8
        $grid = New-Object System.Windows.Controls.Grid
        $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = [System.Windows.GridLength]::Auto
        $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = New-Object System.Windows.GridLength 1, ([System.Windows.GridUnitType]::Star)
        $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = [System.Windows.GridLength]::Auto
        [void]$grid.ColumnDefinitions.Add($c0); [void]$grid.ColumnDefinitions.Add($c1); [void]$grid.ColumnDefinitions.Add($c2)
        $dot = New-Object System.Windows.Shapes.Rectangle
        $dot.Width = 8; $dot.Height = 8; $dot.Margin = New-Object System.Windows.Thickness 0, 4, 10, 0
        $dot.VerticalAlignment = "Top"
        $dot.Fill = Get-PcSetupStatusBrush $App ([string]$c.Status)
        [System.Windows.Controls.Grid]::SetColumn($dot, 0)
        $text = New-Object System.Windows.Controls.StackPanel
        $title = New-Object System.Windows.Controls.TextBlock
        $title.Text = [string]$c.Title; $title.FontWeight = "SemiBold"; $title.FontSize = 12
        $detail = New-Object System.Windows.Controls.TextBlock
        $detail.Text = [string]$c.Detail; $detail.TextWrapping = "Wrap"; $detail.FontSize = 11
        $detail.Foreground = Get-UiBrush $App "Muted"; $detail.Margin = New-Object System.Windows.Thickness 0, 2, 0, 0
        [void]$text.Children.Add($title); [void]$text.Children.Add($detail)
        [System.Windows.Controls.Grid]::SetColumn($text, 1)
        [void]$grid.Children.Add($dot); [void]$grid.Children.Add($text)
        if ([string]$c.Fix -ne "") {
            $btn = New-Object System.Windows.Controls.Button
            $btn.Content = [string]$c.Fix
            $btn.Padding = New-Object System.Windows.Thickness 10, 0, 10, 0
            $btn.Margin = New-Object System.Windows.Thickness 10, 0, 0, 0
            $btn.MinHeight = 28; $btn.Height = 28; $btn.FontSize = 11
            $btn.Tag = [string]$c.Id
            $btn.ToolTip = $(if ($c.Admin) { "Needs administrator rights" } else { [string]$c.Fix }) + $(if ($c.Reboot) { " (restart Windows after)" } else { "" })
            Add-UiHandler $btn "Click" "Invoke-UiSetupFix"
            [System.Windows.Controls.Grid]::SetColumn($btn, 2)
            [void]$grid.Children.Add($btn)
        }
        $row.Child = $grid
        [void]$rowsHost.Children.Add($row)
    }
}

function Update-PcSetupView($App) {
    if (-not $App.El.ContainsKey("SetupCheckRows")) { return }
    $facts = Get-HardwareFacts
    $exe = [string]$App.Settings.Exe
    $heap = -1
    if ($exe -ne "" -and [IO.File]::Exists($exe) -and (Test-NvidiaGpu ([string]$facts.Gpu))) {
        try { $heap = Get-UiNvHeapMb $App $facts } catch { $heap = -1 }
    }
    $checks = @(Get-PcSetupChecks -Folders $App.Folders -Settings $App.Settings -HeapMb $heap -Facts $facts)
    $App.PcSetupLoaded = $true
    Render-PcSetupChecks $App $checks
    Update-PcSetupSavePicker $App
}

function Start-UiPcSetupLoad($App, [switch]$Force) {
    if (-not $App.El.ContainsKey("SetupCheckRows")) { return }
    $probe = Get-AppOverride $App "NvHeapProbe"
    if ([bool]$App.Headless -or $null -ne $probe) {
        Update-PcSetupView $App
        return
    }
    if ([bool]$App.PcSetupLoading) { return }
    if (-not $Force -and [bool]$App.PcSetupLoaded -and @($App.PcSetupChecks).Count -gt 0) {
        Render-PcSetupChecks $App $App.PcSetupChecks
        return
    }
    $App.PcSetupLoading = $true
    if (@($App.PcSetupChecks).Count -eq 0) { Render-PcSetupChecks $App @() }
    if ($App.El.ContainsKey("SetupRefresh")) { $App.El.SetupRefresh.IsEnabled = $false }
    $script = @'
param($Folders, $Settings)
$facts = Get-HardwareFacts
$exe = [string]$Settings.Exe
$heap = -1
if ($exe -ne "" -and [IO.File]::Exists($exe) -and (Test-NvidiaGpu ([string]$facts.Gpu))) {
    try { $heap = Get-NvHeapMb $exe } catch { $heap = -1 }
}
$checks = @(Get-PcSetupChecks -Folders $Folders -Settings $Settings -HeapMb $heap -Facts $facts)
$sources = @(Find-PcSetupSaveSources ([string]$Folders.DataDir) "")
[pscustomobject]@{ Checks = $checks; Sources = $sources }
'@
    [void](Start-UiJob $App "pc-setup" $script @($App.Folders, $App.Settings) "Complete-UiPcSetupLoad")
}

function Complete-UiPcSetupLoad($App, $Result, [string]$ErrorText) {
    $App.PcSetupLoading = $false
    $App.PcSetupLoaded = $true
    if ($App.El.ContainsKey("SetupRefresh")) { $App.El.SetupRefresh.IsEnabled = $true }
    if ($ErrorText -ne "" -or $null -eq $Result) {
        Render-PcSetupChecks $App $App.PcSetupChecks
        Set-Status $App "PC Setup check failed: $ErrorText" "warn"
        return
    }
    $checksOut = if ($null -ne $Result.PSObject.Properties["Checks"] -and $null -ne $Result.Checks) { @($Result.Checks) } else { @() }
    Render-PcSetupChecks $App $checksOut
    if ($null -ne $Result.PSObject.Properties["Sources"]) {
        $App.PcSetupSourcesLoaded = $true
        $srcOut = if ($null -ne $Result.Sources) { @($Result.Sources) } else { @() }
        Set-PcSetupSavePickerItems $App $srcOut ""
    }
}

function Set-PcSetupSavePickerItems($App, $Sources, [string]$Extra = "") {
    if (-not $App.El.ContainsKey("SetupSavePicker")) { return }
    $current = [string]$App.Folders.DataDir
    $rawList = if ($null -ne $Sources) { @($Sources) } else { @() }
    $list = @($rawList | Where-Object { $null -ne $_ -and $null -ne $_.PSObject.Properties["DataDir"] })
    $App.PcSetupSaveSources = $list
    $picker = $App.El.SetupSavePicker
    $picker.ItemsSource = $null
    $picker.Items.Clear()
    $picker.DisplayMemberPath = ""
    $picker.SelectedValuePath = ""
    $count = 0
    foreach ($s in $list) {
        $newestVal = if ($null -ne $s.PSObject.Properties["Newest"]) { $s.Newest } else { $null }
        $when = if ($null -ne $newestVal) { ([datetime]$newestVal).ToLocalTime().ToString("yyyy-MM-dd") } else { "?" }
        $dot = Get-Dot
        $label = "{0}  $dot  {1} slots  $dot  {2}" -f [string]$s.Label, [int]$s.Slots, $when
        $cbi = New-Object System.Windows.Controls.ComboBoxItem
        $cbi.Content = $label
        $cbi.Tag = [string]$s.DataDir
        $cbi.ToolTip = [string]$s.DataDir
        [void]$picker.Items.Add($cbi)
        $count++
    }
    if ($count -gt 0) {
        $picker.SelectedIndex = 0
    } else {
        $cbi = New-Object System.Windows.Controls.ComboBoxItem
        $cbi.Content = if ([bool]$App.PcSetupSourcesLoading) { "Scanning for other installs..." } else { "No other installs found" }
        $cbi.Tag = ""
        [void]$picker.Items.Add($cbi)
        $picker.SelectedIndex = 0
    }
    $status = if ([bool]$App.PcSetupSourcesLoading) { "Scanning for other installs..." } elseif ($count -eq 0) { "No other installs with story saves were found. Use Browse to pick a folder." } else { "$count save source(s) found." }
    if ([string]$Extra -ne "") {
        $resolved = Resolve-SaveDataDir $Extra
        $cur = ""
        try { if ($current -ne "") { $cur = [IO.Path]::GetFullPath($current).TrimEnd('\') } } catch { }
        if ($null -ne $resolved) {
            $res = $resolved
            try { $res = [IO.Path]::GetFullPath($resolved).TrimEnd('\') } catch { }
            if ($cur -ne "" -and [string]::Equals($res, $cur, [StringComparison]::OrdinalIgnoreCase)) {
                $status = "That folder is already this install's active data folder. Pick a different install folder to import from."
            }
        } elseif ($count -eq 0) {
            $status = "No story saves found in that folder."
        }
    }
    if ($App.El.ContainsKey("SetupSaveStatus")) { $App.El.SetupSaveStatus.Text = $status }
    if ($App.El.ContainsKey("SetupSaveImport")) { $App.El.SetupSaveImport.IsEnabled = $count -gt 0 }
}

function Start-UiSaveSourcesLoad($App, [switch]$Force) {
    if ([bool]$App.Headless) { Update-PcSetupSavePicker $App; return }
    if ([bool]$App.PcSetupSourcesLoading) { return }
    if (-not $Force -and [bool]$App.PcSetupSourcesLoaded) {
        Set-PcSetupSavePickerItems $App $App.PcSetupSaveSources ""
        return
    }
    $App.PcSetupSourcesLoading = $true
    Set-PcSetupSavePickerItems $App @() ""
    $dataDir = [string]$App.Folders.DataDir
    [void](Start-UiJob $App "save-sources" 'param($d) [pscustomobject]@{ Sources = @(Find-PcSetupSaveSources $d "") }' @($dataDir) "Complete-UiSaveSourcesLoad")
}

function Complete-UiSaveSourcesLoad($App, $Result, [string]$ErrorText) {
    $App.PcSetupSourcesLoading = $false
    $App.PcSetupSourcesLoaded = $true
    $sources = if ($ErrorText -eq "" -and $null -ne $Result -and $null -ne $Result.PSObject.Properties["Sources"] -and $null -ne $Result.Sources) { @($Result.Sources) } else { @() }
    Set-PcSetupSavePickerItems $App $sources ""
}

function Update-PcSetupSavePicker($App, [string]$Extra = "") {
    if (-not $App.El.ContainsKey("SetupSavePicker")) { return }
    $current = [string]$App.Folders.DataDir
    $sources = @(Find-PcSetupSaveSources $current $Extra)
    $App.PcSetupSourcesLoaded = $true
    Set-PcSetupSavePickerItems $App $sources $Extra
}

function Update-DlcView($App) {
    # Owned add-on toggles (launcher-only rows) composed into REBAR_OWNED at launch.
    if (-not $App.El.ContainsKey("DlcPackRows")) { return }
    $rowsHost = $App.El.DlcPackRows
    $rowsHost.Children.Clear()
    $names = Get-SwitchRowNames
    $catalog = Get-OwnedPackCatalog
    $App.Loading = $true
    try {
        foreach ($key in @($catalog.Keys)) {
            $pack = $catalog[$key]
            $titleText = if ($names.Contains($key)) { [string]$names[$key] } else { $key }
            $row = New-Object System.Windows.Controls.Border
            $row.Padding = New-Object System.Windows.Thickness 0, 0, 0, 12
            $grid = New-Object System.Windows.Controls.Grid
            $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = New-Object System.Windows.GridLength 1, ([System.Windows.GridUnitType]::Star)
            $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = [System.Windows.GridLength]::Auto
            [void]$grid.ColumnDefinitions.Add($c0); [void]$grid.ColumnDefinitions.Add($c1)
            $text = New-Object System.Windows.Controls.StackPanel
            $title = New-Object System.Windows.Controls.TextBlock
            $title.Text = $titleText; $title.FontWeight = "SemiBold"; $title.FontSize = 12
            $detail = New-Object System.Windows.Controls.TextBlock
            $detail.Text = [string]$pack.Help; $detail.TextWrapping = "Wrap"; $detail.FontSize = 11
            $detail.Foreground = Get-UiBrush $App "Muted"; $detail.Margin = New-Object System.Windows.Thickness 0, 2, 0, 0
            $idLine = New-Object System.Windows.Controls.TextBlock
            $idLine.Text = "Store ID $($pack.StoreId)"; $idLine.FontSize = 10.5
            $idLine.Foreground = Get-UiBrush $App "Muted"; $idLine.Margin = New-Object System.Windows.Thickness 0, 2, 0, 0
            [void]$text.Children.Add($title); [void]$text.Children.Add($detail); [void]$text.Children.Add($idLine)
            [System.Windows.Controls.Grid]::SetColumn($text, 0)
            $cb = New-Object System.Windows.Controls.CheckBox
            $cb.Tag = $key
            $cb.VerticalAlignment = "Top"
            $cb.Margin = New-Object System.Windows.Thickness 12, 2, 0, 0
            $cb.IsChecked = Test-SwitchWordOn (Get-SwitchValue $App.Settings $key)
            $cb.ToolTip = "Unlock $titleText"
            Add-UiHandler $cb "Click" "Invoke-UiDlcPackChanged"
            [System.Windows.Controls.Grid]::SetColumn($cb, 1)
            [void]$grid.Children.Add($text); [void]$grid.Children.Add($cb)
            $row.Child = $grid
            [void]$rowsHost.Children.Add($row)
        }
    } finally { $App.Loading = $false }
    Update-DlcOwnedStatus $App
}

function Update-DlcOwnedStatus($App) {
    if (-not $App.El.ContainsKey("DlcOwnedStatus")) { return }
    $grid = Get-GridTable $App.Settings
    $ids = @(Get-OwnedIdsFromPackRows $grid)
    if ($ids.Count -eq 0 -and $grid.Contains("REBAR_OWNED")) {
        $ids = @(Get-OwnedIdsFromOwnedValue ([string]$grid["REBAR_OWNED"]))
    }
    $App.El.DlcOwnedStatus.Text = if ($ids.Count -eq 0) {
        "No add-ons enabled for next launch."
    } else {
        "$($ids.Count) add-on(s) enabled for next launch."
    }
}

function Invoke-UiDlcPackChanged($App, $Control, $Info) {
    if ($App.Loading) { return }
    $key = [string]$Control.Tag
    if ($key -eq "" -or -not (Get-OwnedPackCatalog).Contains($key)) { return }
    $on = [bool]$Control.IsChecked
    Set-SwitchValue $App.Settings $key $(if ($on) { "1" } else { "0" })
    Save-RebarSettings $App.Settings (Get-RebarPaths $App.Folders).SettingsPath
    Update-DlcOwnedStatus $App
    $names = Get-SwitchRowNames
    $label = if ($names.Contains($key)) { [string]$names[$key] } else { $key }
    Set-Status $App $(if ($on) { "Marked $label as owned." } else { "Cleared ownership for $label." }) "ok"
}

function Get-ModsFolders($App) {
    $extra = if ($null -ne $App.Settings -and $App.Settings.Contains("ModsDir")) { [string]$App.Settings.ModsDir } else { "" }
    $base = @(Get-ModFolders ([string]$App.Settings.Exe) "" $extra)
    # Also surface VISE plugins\ beside rebar.exe if it exists so VISE .asi mods appear in Installed.
    $exe = [string]$App.Settings.Exe
    if ($exe -ne "") {
        $exeDir = [IO.Path]::GetDirectoryName($exe)
        if ($exeDir) {
            $plug = [IO.Path]::Combine($exeDir, "plugins")
            if ([IO.Directory]::Exists($plug)) {
                $hasPlug = @($base | Where-Object { [string]::Equals([string]$_.Path, $plug, [StringComparison]::OrdinalIgnoreCase) }).Count -gt 0
                if (-not $hasPlug) {
                    $base += [pscustomobject]@{ Path = $plug; Label = "VISE plugins"; Exists = $true }
                }
            }
        }
    }
    $base
}

function Get-ModsViewSignature($App, $Entries, [bool]$NoMods, [string]$ExtraDir, [string]$OpenKey) {
    $parts = New-Object System.Collections.Generic.List[string]
    $parts.Add([string]$App.Settings.Exe)
    $parts.Add($ExtraDir)
    $parts.Add($(if ($NoMods) { "1" } else { "0" }))
    $parts.Add($OpenKey)
    $parts.Add($(if ($App.ContainsKey("ModsCardIniPath")) { [string]$App.ModsCardIniPath } else { "" }))
    $parts.Add($(if ($App.ContainsKey("ModsCardIniMode")) { [string]$App.ModsCardIniMode } else { "" }))
    $parts.Add($(if ($App.ContainsKey("ModsUpdateChecking") -and [bool]$App.ModsUpdateChecking) { "1" } else { "0" }))
    $parts.Add($(if ($App.ContainsKey("ModsUpdateInstalling") -and [bool]$App.ModsUpdateInstalling) { "1" } else { "0" }))
    $parts.Add($(if ($App.ContainsKey("ModsUpdateResult")) { [string]$App.ModsUpdateResult } else { "" }))
    foreach ($m in @($Entries)) {
        $cfg = ""
        if ($null -ne $m.PSObject.Properties["ConfigPaths"]) { $cfg = (@($m.ConfigPaths) -join ",") }
        $parts.Add(("{0}|{1}|{2}|{3}|{4}|{5}|{6}" -f [string]$m.Kind, [string]$m.Id, [string]$m.Name, [string]$m.Version, [bool]$m.Enabled, [string]$m.Path, $cfg))
    }
    if ($App.ContainsKey("ModsUpdateMap") -and $null -ne $App.ModsUpdateMap) {
        foreach ($key in @($App.ModsUpdateMap.Keys | Sort-Object)) {
            $row = $App.ModsUpdateMap[$key]
            $parts.Add(("{0}|{1}|{2}|{3}" -f $key, [bool]$row.HasUpdate, [string]$row.Latest, [string]$row.Error))
        }
    }
    ($parts -join "`n")
}

function Test-ModsEditorDirty($App) {
    if ($App.ContainsKey("ModsOpenConfigKey") -and [string]$App.ModsOpenConfigKey -ne "") {
        try {
            $now = Read-InstalledModCardIniText $App
            if ($null -ne $now -and [string]$now -ne [string]$App.ModsCardIniOriginal) { return $true }
        } catch { }
    }
    if ($App.El.ContainsKey("ModsIniEditor") -and [string]$App.ModsIniCurrentPath -ne "") {
        $text = if ([string]$App.ModsIniMode -eq "visual") {
            try { [string](Read-ModsIniVisualText $App) } catch { [string]$App.El.ModsIniEditor.Text }
        } else { [string]$App.El.ModsIniEditor.Text }
        if ($text -ne "" -and $text -ne [string]$App.ModsIniOriginalText) { return $true }
    }
    $false
}

function Update-ModsView($App, [switch]$SkipSync, [switch]$Force) {
    if (-not $App.El.ContainsKey("ModsRows")) { return }
    $live = -not ([bool]$App.Headless -or $null -eq $App.Root)
    # A live window syncs files in the background. Doing that copy on the UI thread freezes the page.
    $installBusy = $false
    if ($null -ne $App.Jobs) {
        $installBusy = @($App.Jobs.ToArray() | Where-Object { [string]$_.Name -like "install-*" }).Count -gt 0
    }
    if (-not $live -and -not $SkipSync -and -not $installBusy) { try { Sync-RebarManagedMods ([string]$App.Settings.Exe) } catch { } }
    if ($live) {
        if (-not [bool]$App.ModsPageApply) {
            if ($Force) { $App.ModsPageSnapshotStale = $true }
            if (-not (Test-ModsPageSnapshotReady $App)) {
                Start-UiModsPageLoad $App -Force:$Force
                if ($App.El.ModsRows.Children.Count -eq 0) {
                    $wait = New-Object System.Windows.Controls.TextBlock
                    $wait.Text = "Loading installed mods..."
                    $wait.FontSize = 11.5
                    $wait.Foreground = Get-UiBrush $App "Muted"
                    [void]$App.El.ModsRows.Children.Add($wait)
                }
                return
            }
        }
        if (Test-ModsPageSnapshotReady $App) {
            $folders = @($App.ModsPageSnapshot.Folders)
            $entries = @($App.ModsPageSnapshot.Entries)
        } else {
            $folders = @(Get-ModsFolders $App)
            $entries = @(Get-InstalledModsPageEntries $App)
        }
    } else {
        $folders = @(Get-ModsFolders $App)
        $entries = @(Get-InstalledModsPageEntries $App)
    }
    $noMods = Test-SwitchWordOn (Get-SwitchValue $App.Settings "REBAR_NO_MODS")
    $extraDir = if ($null -ne $App.Settings -and $App.Settings.Contains("ModsDir")) { [string]$App.Settings.ModsDir } else { "" }
    $openKey = if ($App.ContainsKey("ModsOpenConfigKey")) { [string]$App.ModsOpenConfigKey } else { "" }
    $sig = Get-ModsViewSignature $App $entries $noMods $extraDir $openKey
    $installSig = (@($entries | ForEach-Object { "{0}|{1}|{2}" -f [string]$_.Id, [string]$_.Name, [bool]$_.Enabled }) -join ";")
    $installSame = $App.ContainsKey("ModsInstallSig") -and [string]$App.ModsInstallSig -eq $installSig
    if (-not $Force -and $installSame -and $App.ContainsKey("ModsViewSig") -and [string]$App.ModsViewSig -eq $sig -and $App.El.ModsRows.Children.Count -gt 0) { return }
    if (-not $Force -and (Test-ModsEditorDirty $App)) { return }
    if (-not $App.ContainsKey("ModsInstallSig") -or [string]$App.ModsInstallSig -ne $installSig) { $App.ModsCatalogFresh = $false }
    $App.ModsViewSig = $sig
    $App.ModsInstallSig = $installSig

    $App.Loading = $true
    try {
        if ($App.El.ContainsKey("ModsDisableAll")) { $App.El.ModsDisableAll.IsChecked = [bool]$noMods }
        if ($App.El.ContainsKey("ModsExtraDirBox")) {
            $App.El.ModsExtraDirBox.Text = if ($extraDir -eq "") { "" } else { Get-RebarPathLabel $extraDir }
            $App.El.ModsExtraDirBox.ToolTip = if ($extraDir -eq "") { "No extra mods folder linked" } else { $extraDir }
        }
        if ($App.El.ContainsKey("ModsExtraDirClear")) { $App.El.ModsExtraDirClear.IsEnabled = ($extraDir -ne "") }
        if ($App.El.ContainsKey("ModsUpdateStatus")) {
            $checking = $App.ContainsKey("ModsUpdateChecking") -and [bool]$App.ModsUpdateChecking
            $installing = $App.ContainsKey("ModsUpdateInstalling") -and [bool]$App.ModsUpdateInstalling
            $updating = if ($installing) { [int]$App.ModsUpdateInstallCount } else { 0 }
            $rows = @()
            if ($App.ContainsKey("ModsUpdateMap") -and $null -ne $App.ModsUpdateMap) { $rows = @($App.ModsUpdateMap.Values) }
            if ($installing) {
                $App.El.ModsUpdateStatus.Text = Get-ModsUpdateSummary $rows $false $updating
            } elseif ($checking) {
                $kept = if ($App.ContainsKey("ModsUpdateResult")) { [string]$App.ModsUpdateResult } else { "" }
                $App.El.ModsUpdateStatus.Text = if ($kept -ne "") { "$kept Checking again..." } else { Get-ModsUpdateSummary $rows $true }
            } elseif ($App.ContainsKey("ModsUpdateResult") -and [string]$App.ModsUpdateResult -ne "") {
                $App.El.ModsUpdateStatus.Text = [string]$App.ModsUpdateResult
            } elseif ($rows.Count -gt 0 -or ($App.ContainsKey("ModsUpdateChecked") -and [bool]$App.ModsUpdateChecked)) {
                $App.El.ModsUpdateStatus.Text = Get-ModsUpdateSummary $rows $false
            } else {
                $App.El.ModsUpdateStatus.Text = ""
            }
        }
        $updateBusy = ([bool]$App.ModsUpdateChecking) -or ($App.ContainsKey("ModsUpdateInstalling") -and [bool]$App.ModsUpdateInstalling)
        if ($App.El.ContainsKey("ModsUpdateAll")) {
            $ready = $false
            if ($App.ContainsKey("ModsUpdateMap") -and $null -ne $App.ModsUpdateMap) {
                $ready = @($App.ModsUpdateMap.Values | Where-Object { [bool]$_.HasUpdate }).Count -gt 0
            }
            $App.El.ModsUpdateAll.IsEnabled = $ready -and -not $updateBusy
        }
        if ($App.El.ContainsKey("ModsCheckUpdates")) { $App.El.ModsCheckUpdates.IsEnabled = -not $updateBusy }
        $App.El.ModsRows.Children.Clear()
        foreach ($m in $entries) {
            $isManaged = ([string]$m.Kind -eq "managed")
            $displayName = if ($isManaged) { [string]$m.Name } else { Get-RebarFriendlyName ([string]$m.Name) }
            $configKey = Get-InstalledModConfigKey $m

            $card = New-Object System.Windows.Controls.Border
            $card.Padding = New-Object System.Windows.Thickness 12, 9, 12, 9
            $card.Margin = New-Object System.Windows.Thickness 0, 0, 0, 8
            $card.BorderThickness = New-Object System.Windows.Thickness 1
            $card.BorderBrush = Get-UiBrush $App $(if ($m.Enabled -and -not $noMods) { "Ok" } else { "Line" })
            $card.Background = Get-UiBrush $App "Field"

            $stack = New-Object System.Windows.Controls.StackPanel
            $grid = New-Object System.Windows.Controls.Grid
            $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = New-Object System.Windows.GridLength 1, ([System.Windows.GridUnitType]::Star)
            $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = [System.Windows.GridLength]::Auto
            [void]$grid.ColumnDefinitions.Add($c0); [void]$grid.ColumnDefinitions.Add($c1)

            $text = New-Object System.Windows.Controls.StackPanel
            $head = New-Object System.Windows.Controls.WrapPanel
            $title = New-Object System.Windows.Controls.TextBlock
            $title.Text = $displayName; $title.FontWeight = "SemiBold"; $title.FontSize = 12.5
            if (-not $isManaged) { $title.ToolTip = [string]$m.Name }
            $title.Margin = New-Object System.Windows.Thickness 0, 0, 8, 0
            [void]$head.Children.Add($title)

            $stateBadge = New-Object System.Windows.Controls.TextBlock
            $stateBadge.FontSize = 10; $stateBadge.FontWeight = "SemiBold"; $stateBadge.VerticalAlignment = "Center"
            $stateBadge.Margin = New-Object System.Windows.Thickness 0, 0, 8, 0
            if ($noMods -and -not $isManaged) {
                $stateBadge.Text = "PAUSED"
                $stateBadge.Foreground = Get-UiBrush $App "Muted"
            } elseif ($m.Enabled) {
                $stateBadge.Text = "ENABLED"
                $stateBadge.Foreground = Get-UiBrush $App "Ok"
            } else {
                $stateBadge.Text = "DISABLED"
                $stateBadge.Foreground = Get-UiBrush $App "Muted"
            }
            [void]$head.Children.Add($stateBadge)

            $upd = $null
            if ($isManaged) { $upd = Get-InstalledModUpdateRow $App ([string]$m.Id) }
            if ($null -ne $upd -and [bool]$upd.HasUpdate) {
                $upBadge = New-Object System.Windows.Controls.TextBlock
                $upBadge.Text = "UPDATE AVAILABLE"
                $upBadge.FontSize = 10; $upBadge.FontWeight = "SemiBold"; $upBadge.VerticalAlignment = "Center"
                $upBadge.Margin = New-Object System.Windows.Thickness 0, 0, 8, 0
                $upBadge.Foreground = Get-UiBrush $App "Teal"
                [void]$head.Children.Add($upBadge)
            }

            if ([string]$m.Version -ne "") {
                $ver = New-Object System.Windows.Controls.TextBlock
                $ver.Text = [string]$m.Version; $ver.FontSize = 10.5; $ver.VerticalAlignment = "Center"
                $ver.Foreground = Get-UiBrush $App "Muted"
                if ($null -ne $upd -and [bool]$upd.HasUpdate -and [string]$upd.Latest -ne "") { $ver.Text = "$($m.Version) -> $($upd.Latest)" }
                [void]$head.Children.Add($ver)
            }
            [void]$text.Children.Add($head)

            if ($isManaged) {
                $note = [string]$m.Detail
            } else {
                $note = "$((Format-ModSize $m.Size)) $(Get-Dot) $($m.Folder)"
                if ($m.Shadowed) { $note += " (overridden by earlier folder)" }
                if ($m.Duplicate) { $note += " (duplicate copy)" }
            }
            if ($null -ne $upd -and [string]$upd.Error -ne "") { $note = "$note  Could not check for updates." }
            $detail = New-Object System.Windows.Controls.TextBlock
            $detail.Text = $note; $detail.TextWrapping = "Wrap"; $detail.FontSize = 10.5
            $detail.Foreground = Get-UiBrush $App "Muted"; $detail.Margin = New-Object System.Windows.Thickness 0, 2, 0, 0
            [void]$text.Children.Add($detail)
            [System.Windows.Controls.Grid]::SetColumn($text, 0)

            $actions = New-Object System.Windows.Controls.StackPanel
            $actions.Orientation = "Horizontal"
            $actions.VerticalAlignment = "Center"
            $actions.Margin = New-Object System.Windows.Thickness 10, 0, 0, 0

            $cfgPaths = @()
            if ($null -ne $m.PSObject.Properties["ConfigPaths"]) { $cfgPaths = @($m.ConfigPaths | Where-Object { $_ -ne "" }) }
            $iniCand = [string]$m.IniPath
            if ($cfgPaths.Count -eq 0 -and $iniCand -eq "" -and -not $isManaged) {
                $modDir = [IO.Path]::GetDirectoryName([string]$m.Path)
                $modFile = ([string]$m.Name) -replace '\.off$', ''
                $stem = [IO.Path]::GetFileNameWithoutExtension($modFile)
                if ($modDir) { $iniCand = [IO.Path]::Combine($modDir, "$stem.ini") }
                if ($iniCand -ne "" -and [IO.File]::Exists($iniCand)) { $cfgPaths = @($iniCand) }
            }
            if ($cfgPaths.Count -gt 0 -or ($iniCand -ne "" -and [IO.File]::Exists($iniCand))) {
                $cfgBtn = New-Object System.Windows.Controls.Button
                $cfgBtn.Content = if ($openKey -eq $configKey) { "Hide" } else { "Config" }
                $cfgBtn.Tag = [pscustomobject]@{ Key = $configKey; Path = $(if ($cfgPaths.Count -gt 0) { [string]$cfgPaths[0] } else { $iniCand }) }
                $cfgBtn.MinHeight = 24; $cfgBtn.Height = 24; $cfgBtn.Padding = New-Object System.Windows.Thickness 9, 0, 9, 0; $cfgBtn.FontSize = 11
                $cfgBtn.Margin = New-Object System.Windows.Thickness 0, 0, 8, 0
                Add-UiHandler $cfgBtn "Click" "Invoke-UiInstalledModConfigure"
                [void]$actions.Children.Add($cfgBtn)
            }

            if ($null -ne $upd -and [bool]$upd.HasUpdate) {
                $upBtn = New-Object System.Windows.Controls.Button
                $upBtn.Content = "Update"
                $upBtn.Tag = [string]$m.Id
                $upBtn.MinHeight = 24; $upBtn.Height = 24; $upBtn.Padding = New-Object System.Windows.Thickness 9, 0, 9, 0; $upBtn.FontSize = 11
                $upBtn.Margin = New-Object System.Windows.Thickness 0, 0, 8, 0
                try { $upBtn.Style = $App.Root.FindResource("Primary") } catch { }
                $upBtn.IsEnabled = -not ($App.ContainsKey("ModsUpdateInstalling") -and [bool]$App.ModsUpdateInstalling)
                Add-UiHandler $upBtn "Click" "Invoke-UiInstalledModUpdate"
                [void]$actions.Children.Add($upBtn)
            }

            if ([bool]$m.CanToggle) {
                $cb = New-Object System.Windows.Controls.CheckBox
                $cb.Tag = [pscustomobject]@{
                    Kind = [string]$m.Kind
                    Id = [string]$m.Id
                    Path = [string]$m.Path
                    Name = $displayName
                }
                $cb.VerticalAlignment = "Center"
                $cb.Margin = New-Object System.Windows.Thickness 0, 0, 8, 0
                $cb.IsChecked = [bool]$m.Enabled
                $cb.ToolTip = if ($m.Enabled) { "Enabled. Uncheck to disable without uninstalling." } else { "Disabled. Check to re-enable." }
                Add-UiHandler $cb "Click" "Invoke-UiModToggled"
                [void]$actions.Children.Add($cb)
            }

            $rmBtn = New-Object System.Windows.Controls.Button
            $rmBtn.Content = "Uninstall"
            $rmBtn.Tag = [pscustomobject]@{
                ManifestId = [string]$m.ManifestId
                Path       = [string]$m.Path
                Name       = $displayName
                Kind       = [string]$m.Kind
            }
            $rmBtn.MinHeight = 24; $rmBtn.Height = 24; $rmBtn.Padding = New-Object System.Windows.Thickness 9, 0, 9, 0; $rmBtn.FontSize = 11
            Add-UiHandler $rmBtn "Click" "Invoke-UiInstalledModRemoveFile"
            [void]$actions.Children.Add($rmBtn)

            [System.Windows.Controls.Grid]::SetColumn($actions, 1)
            [void]$grid.Children.Add($text); [void]$grid.Children.Add($actions)
            [void]$stack.Children.Add($grid)
            if ($openKey -ne "" -and $openKey -eq $configKey) { Add-InstalledModConfigPanel $App $stack $m }
            $card.Child = $stack
            [void]$App.El.ModsRows.Children.Add($card)
        }
        if ($entries.Count -eq 0) {
            $none = New-Object System.Windows.Controls.TextBlock
            $none.Text = "No mods installed. Open Catalog, or install an archive."
            $none.FontSize = 11.5; $none.TextWrapping = "Wrap"
            $none.Foreground = Get-UiBrush $App "Muted"; $none.Margin = New-Object System.Windows.Thickness 0, 2, 0, 6
            [void]$App.El.ModsRows.Children.Add($none)
        }
        if ($App.El.ContainsKey("ModsFolderRows")) {
            $App.El.ModsFolderRows.Children.Clear()
            foreach ($f in $folders) {
                $card = New-Object System.Windows.Controls.Border
                $card.Background = Get-UiBrush $App "Field"
                $card.BorderBrush = Get-UiBrush $App $(if ($f.Exists) { "Ok" } else { "Line" })
                $card.BorderThickness = New-Object System.Windows.Thickness 1
                $card.CornerRadius = New-Object System.Windows.CornerRadius 8
                $card.Padding = New-Object System.Windows.Thickness 10, 8, 10, 8
                $card.Margin = New-Object System.Windows.Thickness 0, 0, 0, 6
                $card.Tag = [string]$f.Path
                $card.ToolTip = [string]$f.Path
                $row = New-Object System.Windows.Controls.DockPanel
                $state = New-Object System.Windows.Controls.TextBlock
                $state.Text = if ($f.Exists) { "Ready" } else { "Not created" }
                $state.FontSize = 11
                $state.FontWeight = "SemiBold"
                $state.Foreground = Get-UiBrush $App $(if ($f.Exists) { "Ok" } else { "Muted" })
                $state.VerticalAlignment = "Center"
                [System.Windows.Controls.DockPanel]::SetDock($state, "Right")
                $label = New-Object System.Windows.Controls.TextBlock
                $label.Text = [string]$f.Label
                $label.FontSize = 12
                $label.FontWeight = "SemiBold"
                $label.Foreground = Get-UiBrush $App "Text"
                $label.VerticalAlignment = "Center"
                [void]$row.Children.Add($state)
                [void]$row.Children.Add($label)
                $card.Child = $row
                [void]$App.El.ModsFolderRows.Children.Add($card)
            }
        }
        if ($App.El.ContainsKey("ModsSummary")) { $App.El.ModsSummary.Text = Get-InstalledModsPageSummary $entries $noMods }
    } finally { $App.Loading = $false }
}

function Invoke-UiModToggled($App, $Control, $Info) {
    if ($App.Loading) { return }
    $tag = $Control.Tag
    $want = [bool]$Control.IsChecked
    $live = -not ([bool]$App.Headless -or $null -eq $App.Root)
    try {
        if ($tag -is [string]) {
            [void](Set-InstalledFileModEnabled $App ([string]$tag) $want -SkipSync:$live)
            $leaf = [IO.Path]::GetFileName([string]$tag)
            if ($want) { Set-Status $App "$(Get-RebarFriendlyName $leaf) is on for the next launch." "ok" }
            else { Set-Status $App "$(Get-RebarFriendlyName $leaf) is off. It stays installed." "ok" }
        } elseif ([string]$tag.Kind -eq "managed") {
            [void](Set-ManagedModEnabled ([string]$tag.Id) $want ([string]$App.Settings.Exe) -SkipSync:$live)
            if ($want) { Set-Status $App "$($tag.Name) is on for the next launch." "ok" }
            else { Set-Status $App "$($tag.Name) is off. It stays installed." "ok" }
        } else {
            [void](Set-InstalledFileModEnabled $App ([string]$tag.Path) $want -SkipSync:$live)
            $leaf = [IO.Path]::GetFileName([string]$tag.Path)
            if ($want) { Set-Status $App "$(Get-RebarFriendlyName $leaf) is on for the next launch." "ok" }
            else { Set-Status $App "$(Get-RebarFriendlyName $leaf) is off. It stays installed." "ok" }
        }
    } catch {
        Set-Status $App $_.Exception.Message "warn"
    }
    if ($live) { Start-UiModsSync $App }
    Update-ModsView $App -SkipSync -Force
    Update-ModsPrereqBanner $App
}

function Invoke-UiInstalledModConfigure($App, $Control, $Info) {
    $tag = $Control.Tag
    $key = [string]$tag.Key
    if ([string]$App.ModsOpenConfigKey -eq $key) {
        $App.ModsOpenConfigKey = ""
        $App.ModsCardIniPath = ""
    } else {
        $App.ModsOpenConfigKey = $key
        $App.ModsCardIniPath = [string]$tag.Path
        $App.ModsCardIniMode = "visual"
    }
    Update-ModsView $App -SkipSync
}

function Invoke-UiInstalledModConfigPicked($App, $Control, $Info) {
    if ($App.Loading) { return }
    $sel = $Control.SelectedItem
    if ($null -eq $sel) { return }
    $path = [string]$sel.Tag
    if ($path -eq "" -or $path -ieq [string]$App.ModsCardIniPath) { return }
    $App.ModsCardIniPath = $path
    Update-ModsView $App -SkipSync -Force
}

function Invoke-UiInstalledModConfigMode($App, $Control, $Info) {
    $mode = if ($null -ne $Control -and [string]$Control.Tag -ne "") { [string]$Control.Tag } else { "visual" }
    if ($mode -ne "raw") { $mode = "visual" }
    if ([string]$App.ModsCardIniMode -ne $mode) {
        try { $App.ModsCardIniRawText = Read-InstalledModCardIniText $App } catch { }
        $App.ModsCardIniMode = $mode
    }
    Update-ModsView $App -SkipSync
}

function Invoke-UiInstalledModConfigSave($App, $Control, $Info) {
    $p = [string]$App.ModsCardIniPath
    if ($p -eq "") { Set-Status $App "No config file selected." "warn"; return }
    try {
        if ([string]$App.ModsCardIniMode -eq "raw" -and $null -ne $App.ModsCardIniBox) {
            $App.ModsCardIniRawText = [string]$App.ModsCardIniBox.Text
        }
        $text = Read-InstalledModCardIniText $App
        [void](Save-ModIniFile $p $text ([string]$App.Settings.Exe))
        Request-UiModsSync $App
        $App.ModsCardIniOriginal = $text
        Update-ModsIniPicker $App -Force
        Update-ModsView $App -SkipSync -Force
        Update-ModsPrereqBanner $App
        Set-Status $App "Config saved." "ok"
    } catch {
        Set-Status $App "Could not save config: $($_.Exception.Message)" "bad"
    }
}

function Invoke-UiInstalledModConfigRevert($App, $Control, $Info) {
    $App.ModsCardIniMode = "visual"
    Update-ModsView $App -SkipSync
    Set-Status $App "Reverted unsaved changes." "info"
}

function Start-UiModsPageLoad($App, [switch]$Force) {
    if ([bool]$App.Headless -or $null -eq $App.Root) { return }
    if ([bool]$App.ModsPageLoading) {
        if ($Force) { $App.ModsPageLoadAgain = $true }
        return
    }
    if (-not $Force -and (Test-ModsPageSnapshotReady $App)) { return }
    $App.ModsPageLoading = $true
    $App.ModsPageLoadAgain = $false
    $App.ModsPageLoadEpoch = $(if ($App.ContainsKey("ModsPageDataEpoch")) { [int]$App.ModsPageDataEpoch } else { 0 })
    $exe = [string]$App.Settings.Exe
    $modsDir = if ($null -ne $App.Settings -and $App.Settings.Contains("ModsDir")) { [string]$App.Settings.ModsDir } else { "" }
    $script = @'
param($Exe, $ModsDir)
Get-ModsPageSnapshot $Exe $ModsDir
'@
    [void](Start-UiJob $App "mods-page" $script @($exe, $modsDir) "Complete-UiModsPageLoad")
}

function Complete-UiModsPageLoad($App, $Result, [string]$ErrorText) {
    $App.ModsPageLoading = $false
    $loadEpoch = if ($App.ContainsKey("ModsPageLoadEpoch")) { [int]$App.ModsPageLoadEpoch } else { 0 }
    $dataEpoch = if ($App.ContainsKey("ModsPageDataEpoch")) { [int]$App.ModsPageDataEpoch } else { 0 }
    # A scan that started before a mod finished updating would put the old version back.
    $outdated = $loadEpoch -ne $dataEpoch
    if (-not $outdated -and $ErrorText -eq "" -and $null -ne $Result) {
        $App.ModsPageSnapshot = $Result
        $App.ModsPageSnapshotStale = $false
    }
    $again = [bool]$App.ModsPageLoadAgain -or $outdated
    $App.ModsPageLoadAgain = $false
    # Draw what we have before another scan starts. Dropping the draw left the cards on the old versions.
    if ([string]$App.Page -eq "Mods" -and -not $outdated) {
        $App.ModsPageApply = $true
        try {
            Update-ModsPrereqBanner $App
            Update-ModsView $App -SkipSync
            Update-ModsIniPicker $App
        } catch { }
        finally { $App.ModsPageApply = $false }
    }
    if ($again) {
        $App.ModsPageSnapshotStale = $true
        Start-UiModsPageLoad $App -Force
    }
}

function Start-UiModsUpdateCheck($App, [switch]$Force) {
    if ([bool]$App.Headless -or $null -eq $App.Root) { return }
    if ($App.ContainsKey("ModsUpdateInstalling") -and [bool]$App.ModsUpdateInstalling) {
        if ($Force) { $App.ModsUpdateCheckAgain = $true }
        return
    }
    if ([bool]$App.ModsUpdateChecking) {
        if ($Force) { $App.ModsUpdateCheckAgain = $true }
        return
    }
    if (-not $Force -and [bool]$App.ModsUpdateChecked) { return }
    $App.ModsUpdateChecking = $true
    if ($App.El.ContainsKey("ModsUpdateStatus")) {
        $kept = if ($App.ContainsKey("ModsUpdateResult")) { [string]$App.ModsUpdateResult } else { "" }
        $App.El.ModsUpdateStatus.Text = if ($kept -ne "") { "$kept Checking again..." } else { Get-ModsUpdateSummary @() $true }
    }
    if ($App.El.ContainsKey("ModsCheckUpdates")) { $App.El.ModsCheckUpdates.IsEnabled = $false }
    if ($App.El.ContainsKey("ModsUpdateAll")) { $App.El.ModsUpdateAll.IsEnabled = $false }
    $exe = [string]$App.Settings.Exe
    $modsDir = if ($null -ne $App.Settings -and $App.Settings.Contains("ModsDir")) { [string]$App.Settings.ModsDir } else { "" }
    $catalog = $App.UnifiedModsCatalog
    $script = @'
param($Exe, $ModsDir, $Catalog)
$scan = @{ Settings = @{ Exe = $Exe; ModsDir = $ModsDir }; UnifiedModsCatalog = $Catalog }
$targets = @(Get-InstalledModUpdateTargets $scan)
$rows = @()
if ($targets.Count -gt 0) { $rows = @(Invoke-InstalledModUpdateCheck $targets) }
[pscustomobject]@{ Rows = $rows; Targets = $targets }
'@
    [void](Start-UiJob $App "mods-update-check" $script @($exe, $modsDir, $catalog) "Complete-UiModsUpdateCheck")
}

function Complete-UiModsUpdateCheck($App, $Result, [string]$ErrorText) {
    $App.ModsUpdateChecking = $false
    $App.ModsUpdateChecked = $true
    $map = @{}
    $rows = @()
    if ($ErrorText -eq "" -and $null -ne $Result) {
        if ($null -ne $Result.PSObject.Properties["Targets"]) { $App.ModsUpdateTargets = @($Result.Targets) }
        if ($null -ne $Result.PSObject.Properties["Rows"]) { $rows = @($Result.Rows) }
        foreach ($row in $rows) {
            if ($null -eq $row -or [string]$row.Id -eq "") { continue }
            $map[([string]$row.Id).ToLowerInvariant()] = $row
        }
        $App.ModsUpdateMap = $map
    } elseif ($App.ContainsKey("ModsUpdateMap") -and $null -ne $App.ModsUpdateMap) {
        $map = $App.ModsUpdateMap
        $rows = @($map.Values)
    }
    if ([bool]$App.ModsUpdateCheckAgain -and -not ([bool]$App.ModsUpdateInstalling)) {
        $App.ModsUpdateCheckAgain = $false
        $App.ModsUpdateChecked = $false
        Start-UiModsUpdateCheck $App -Force
        return
    }
    $App.ModsUpdateResult = ""
    # Always replace "Checking again...". The card redraw waits for the page scan, and skipping
    # this left that text on screen after the check had already finished.
    if ($App.El.ContainsKey("ModsUpdateStatus")) {
        if ($ErrorText -ne "") { $App.El.ModsUpdateStatus.Text = "Could not check mod updates: $ErrorText" }
        else { $App.El.ModsUpdateStatus.Text = Get-ModsUpdateSummary @($map.Values) $false }
    }
    if ($App.El.ContainsKey("ModsCheckUpdates")) { $App.El.ModsCheckUpdates.IsEnabled = $true }
    if ($App.El.ContainsKey("ModsUpdateAll")) {
        $ready = @($rows | Where-Object { $null -ne $_ -and [bool]$_.HasUpdate }).Count -gt 0
        $App.El.ModsUpdateAll.IsEnabled = $ready
    }
    try { Update-ModsPrereqBanner $App } catch { }
    if ([string]$App.Page -eq "Mods" -and (Test-ModsPageSnapshotReady $App)) {
        try {
            $App.ModsPageApply = $true
            Update-ModsView $App -SkipSync
        } catch { }
        finally { $App.ModsPageApply = $false }
    } elseif ([string]$App.Page -eq "Mods") {
        Start-UiModsPageLoad $App -Force
    }
    if ($ErrorText -ne "") { Set-Status $App "Could not check mod updates: $ErrorText" "warn" }
    elseif ([string]$App.Page -eq "Mods" -and [string]$App.ModsSubTab -eq "Installed") {
        Set-Status $App (Get-ModsUpdateSummary @($map.Values) $false) "ok"
    }
}

function Invoke-UiModsCheckUpdates($App, $Control, $Info) {
    $App.ModsUpdateChecked = $false
    Start-UiModsUpdateCheck $App -Force
    Set-Status $App "Checking installed mods for updates..." "info"
}

function Get-UiInstalledModUpdateTarget($App, [string]$Id) {
    foreach ($t in @($App.ModsUpdateTargets)) {
        if ([string]$t.Id -ieq $Id) { return $t }
    }
    $null
}

function Set-UiInstalledModUpdated($App, $Done) {
    # Show the new version and drop UPDATE AVAILABLE as soon as that mod finishes.
    if ($null -eq $App -or $null -eq $Done) { return }
    $id = [string]$Done.Id
    $tag = [string]$Done.Tag
    if ($id -eq "") { return }
    $key = $id.ToLowerInvariant()
    if ($App.ContainsKey("ModsUpdateMap") -and $null -ne $App.ModsUpdateMap -and $App.ModsUpdateMap.ContainsKey($key)) {
        $row = $App.ModsUpdateMap[$key]
        $row.HasUpdate = $false
        $row.Error = ""
        if ($tag -ne "") {
            $row.Version = $tag
            if ($null -ne $row.PSObject.Properties["Latest"]) { $row.Latest = $tag }
        }
    }
    foreach ($t in @($App.ModsUpdateTargets)) {
        if ($null -ne $t -and [string]$t.Id -ieq $id -and $tag -ne "") { $t.Version = $tag }
    }
    if ($App.ContainsKey("ModsPageSnapshot") -and $null -ne $App.ModsPageSnapshot) {
        foreach ($entry in @($App.ModsPageSnapshot.Entries)) {
            if ($null -ne $entry -and [string]$entry.Id -ieq $id -and $tag -ne "") { $entry.Version = $tag }
        }
    }
    if (-not $App.ContainsKey("ModsPageDataEpoch")) { $App.ModsPageDataEpoch = 0 }
    $App.ModsPageDataEpoch = [int]$App.ModsPageDataEpoch + 1
    if ($App.ContainsKey("ModsPageSnapshot") -and $null -ne $App.ModsPageSnapshot) { $App.ModsPageSnapshotStale = $false }
}

function Get-UiModsUpdateFinishText($Updated, $Failed) {
    $done = @($Updated)
    $bad = @($Failed)
    if ($bad.Count -gt 0) { return ("Updated $($done.Count) mod(s). " + ($bad -join " ")) }
    if ($done.Count -eq 1) { return "Updated $($done[0].Name) $($done[0].Tag)." }
    if ($done.Count -gt 1) { return "All mods updated." }
    return "No mod updates to install."
}

function Show-UiModsUpdateProgress($App) {
    $left = 0
    if ($App.ContainsKey("ModsUpdateInstallCount")) { $left = [int]$App.ModsUpdateInstallCount }
    $name = ""
    if ($App.ContainsKey("ModsUpdateCurrent") -and $null -ne $App.ModsUpdateCurrent) { $name = [string]$App.ModsUpdateCurrent.Name }
    $progress = Get-ModsUpdateSummary @() $false $left $name
    if ($App.El.ContainsKey("ModsUpdateStatus")) { $App.El.ModsUpdateStatus.Text = $progress }
    Set-Status $App $progress "info"
}

function Start-UiInstalledModUpdateNext($App) {
    $queue = @($App.ModsUpdateQueue)
    if ($queue.Count -eq 0) {
        Complete-UiInstalledModUpdateBatch $App
        return
    }
    $target = $queue[0]
    $App.ModsUpdateQueue = @($queue | Select-Object -Skip 1)
    $App.ModsUpdateCurrent = $target
    $App.ModsUpdateInstallCount = $queue.Count
    Show-UiModsUpdateProgress $App
    $exe = [string]$App.Settings.Exe
    $game = [string]$App.Folders.GameDir
    $data = [string]$App.Folders.DataDir
    $script = @'
param($Target, $ExePath, $GameDir, $DataDir)
Update-InstalledModFromRelease $Target $ExePath $GameDir $DataDir
'@
    $jobArgs = New-Object object[] 4
    $jobArgs[0] = $target
    $jobArgs[1] = $exe
    $jobArgs[2] = $game
    $jobArgs[3] = $data
    try {
        [void](Start-UiJob $App "install-mod-update" $script $jobArgs "Complete-UiInstalledModUpdates")
    } catch {
        Complete-UiInstalledModUpdates $App $null $_.Exception.Message
    }
}

function Start-UiInstalledModUpdates($App, $Targets) {
    $list = @($Targets)
    if ($App.ContainsKey("ModsUpdateInstalling") -and [bool]$App.ModsUpdateInstalling) {
        if ($App.El.ContainsKey("ModsUpdateStatus")) { $App.El.ModsUpdateStatus.Text = Get-ModsUpdateSummary @() $false ([int]$App.ModsUpdateInstallCount) }
        return
    }
    if ([bool]$App.ModsUpdateChecking) {
        if ($App.El.ContainsKey("ModsUpdateStatus")) { $App.El.ModsUpdateStatus.Text = "Still checking for updates. Try Update all when that finishes." }
        return
    }
    if ($list.Count -eq 0) {
        $App.ModsUpdateResult = "No mod updates to install."
        if ($App.El.ContainsKey("ModsUpdateStatus")) { $App.El.ModsUpdateStatus.Text = [string]$App.ModsUpdateResult }
        Set-Status $App "No mod updates to install." "info"
        return
    }
    $App.ModsUpdateInstalling = $true
    $App.ModsUpdateQueue = @($list)
    $App.ModsUpdateCurrent = $null
    $App.ModsUpdateDone = @()
    $App.ModsUpdateFailed = @()
    $App.ModsUpdateInstallCount = $list.Count
    $App.ModsUpdateResult = ""
    if ($App.El.ContainsKey("ModsUpdateAll")) { $App.El.ModsUpdateAll.IsEnabled = $false }
    if ($App.El.ContainsKey("ModsCheckUpdates")) { $App.El.ModsCheckUpdates.IsEnabled = $false }
    Show-UiModsUpdateProgress $App
    Start-UiInstalledModUpdateNext $App
}

function Complete-UiInstalledModUpdateBatch($App) {
    $App.ModsUpdateInstalling = $false
    $App.ModsUpdateInstallCount = 0
    $App.ModsUpdateCurrent = $null
    $App.ModsUpdateQueue = @()
    $updated = @($App.ModsUpdateDone)
    $failed = @($App.ModsUpdateFailed)
    $App.ModsUpdateResult = Get-UiModsUpdateFinishText $updated $failed
    if ($App.El.ContainsKey("ModsUpdateStatus")) { $App.El.ModsUpdateStatus.Text = [string]$App.ModsUpdateResult }
    Set-Status $App ([string]$App.ModsUpdateResult) $(if ($failed.Count -gt 0) { "warn" } else { "ok" })
    Request-UiModsSync $App
    Update-ModsPrereqBanner $App
    # Redraw the versions already written onto the cards. A forced rescan would hide them again
    # until the scan finished, and the old Update all path then waited on "Checking again...".
    Update-ModsView $App -SkipSync
    Update-ModsIniPicker $App -Force
    Update-ModsCatalogList $App
    if ([bool]$App.ModsUpdateCheckAgain) {
        $App.ModsUpdateCheckAgain = $false
        $App.ModsUpdateChecked = $false
        Start-UiModsUpdateCheck $App -Force
    }
}

function Complete-UiInstalledModUpdates($App, $Result, [string]$ErrorText) {
    $current = $App.ModsUpdateCurrent
    $name = if ($null -ne $current) { [string]$current.Name } else { "Mod" }
    $ok = ($ErrorText -eq "" -and $null -ne $Result -and [bool]$Result.Ok)
    if ($ok) {
        Set-UiInstalledModUpdated $App $Result
        $App.ModsUpdateDone = @($App.ModsUpdateDone) + @($Result)
    } else {
        $why = if ($ErrorText -ne "") { $ErrorText } else { "update failed" }
        $App.ModsUpdateFailed = @($App.ModsUpdateFailed) + @("${name}: $why")
    }
    $left = @($App.ModsUpdateQueue).Count
    $App.ModsUpdateInstallCount = $left
    if ($left -gt 0) {
        try { Update-ModsView $App -SkipSync } catch { }
        Start-UiInstalledModUpdateNext $App
        return
    }
    Complete-UiInstalledModUpdateBatch $App
}

function Watch-UiModsUpdateJobs($App) {
    # If a background check or install ends without its completion handler, do not leave the page
    # on "Checking again..." or "Updating N mods...".
    if ($null -eq $App -or [bool]$App.Headless -or $null -eq $App.Jobs) { return }
    $checking = $App.ContainsKey("ModsUpdateChecking") -and [bool]$App.ModsUpdateChecking
    $installing = $App.ContainsKey("ModsUpdateInstalling") -and [bool]$App.ModsUpdateInstalling
    if (-not $checking -and -not $installing) { return }
    $checkJob = $false
    $installJob = $false
    foreach ($job in @($App.Jobs.ToArray())) {
        if ([string]$job.Name -eq "mods-update-check") { $checkJob = $true }
        if ([string]$job.Name -eq "install-mod-update") { $installJob = $true }
    }
    if ($checking -and -not $checkJob) {
        Complete-UiModsUpdateCheck $App $null "The update check stopped before it finished."
    }
    if ($installing -and -not $installJob) {
        Complete-UiInstalledModUpdates $App $null "The mod update stopped before it finished."
    }
}

function Invoke-UiInstalledModUpdate($App, $Control, $Info) {
    $id = [string]$Control.Tag
    $target = Get-UiInstalledModUpdateTarget $App $id
    if ($null -eq $target -and ($id -ieq "vise" -or $id -ieq "vicehook")) {
        $target = Get-UiLoaderUpdateTarget $id
    }
    if ($null -eq $target) {
        $App.ModsUpdateResult = "That mod has no update source."
        if ($App.El.ContainsKey("ModsUpdateStatus")) { $App.El.ModsUpdateStatus.Text = [string]$App.ModsUpdateResult }
        Set-Status $App "That mod has no update source." "warn"
        return
    }
    Start-UiInstalledModUpdates $App @($target)
}

function Invoke-UiModsUpdateAll($App, $Control, $Info) {
    $ids = @()
    if ($null -ne $App.ModsUpdateMap) {
        $ids = @($App.ModsUpdateMap.Values | Where-Object { [bool]$_.HasUpdate } | ForEach-Object { [string]$_.Id })
    }
    $targets = @()
    foreach ($id in $ids) {
        $t = Get-UiInstalledModUpdateTarget $App $id
        if ($null -ne $t) { $targets += $t }
    }
    if ($targets.Count -eq 0 -and $ids.Count -gt 0) {
        $App.ModsUpdateResult = "Those updates are not ready to install yet. Check for updates, then try again."
        if ($App.El.ContainsKey("ModsUpdateStatus")) { $App.El.ModsUpdateStatus.Text = [string]$App.ModsUpdateResult }
        return
    }
    Start-UiInstalledModUpdates $App $targets
}

function Invoke-UiModsRefresh($App, $Control, $Info) {
    if (-not [bool]$App.Headless -and $null -ne $App.Root) { Start-UiModsSync $App }
    Update-ModsView $App -SkipSync:(-not ([bool]$App.Headless -or $null -eq $App.Root)) -Force
    Update-ModsPrereqBanner $App
    Update-ModsIniPicker $App -Force
    $App.ModsUpdateChecked = $false
    Start-UiModsUpdateCheck $App -Force
    Set-Status $App "Mods list refreshed." "ok"
}

function Invoke-UiModsDisableAll($App, $Control, $Info) {
    if ($App.Loading) { return }
    $on = [bool]$Control.IsChecked
    Set-SwitchValue $App.Settings "REBAR_NO_MODS" $(if ($on) { "1" } else { "0" })
    Save-RebarSettings $App.Settings (Get-RebarPaths $App.Folders).SettingsPath
    Update-ModsView $App -SkipSync
    Set-Status $App $(if ($on) { "Mods disabled for the next launch." } else { "Mods enabled again." }) "ok"
}

function Invoke-UiModsOpen($App, $Control, $Info) {
    $dir = Get-RebarModsRoot
    Open-UiFolder $App $dir -Create -What "mods folder"
}

function Invoke-UiModsExtraDirBrowse($App, $Control, $Info) {
    $pick = Get-AppOverride $App "PickFolder"
    $chosen = ""
    if ($null -ne $pick) { $chosen = [string](& $pick "ModsDir") }
    elseif (-not $App.Headless) {
        $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
        try {
            $dlg.Description = "Choose an extra mods folder"
            if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $chosen = [string]$dlg.SelectedPath }
        } finally { $dlg.Dispose() }
    }
    if ($chosen -eq "") { return }
    $App.Settings.ModsDir = $chosen
    Save-RebarSettings $App.Settings (Get-RebarPaths $App.Folders).SettingsPath
    Request-UiModsSync $App
    Update-ModsView $App -SkipSync -Force
    Set-Status $App "Extra mods folder updated." "ok"
}

function Invoke-UiModsExtraDirClear($App, $Control, $Info) {
    $App.Settings.ModsDir = ""
    Save-RebarSettings $App.Settings (Get-RebarPaths $App.Folders).SettingsPath
    Request-UiModsSync $App
    Update-ModsView $App -SkipSync -Force
    Set-Status $App "Extra mods folder cleared." "ok"
}

function Update-SavesView($App, [ValidateSet("All", "Paths", "Backup")][string]$Part = "All") {
    # -Part lets the page loader fill the page in pieces, one per turn.
    if ($Part -eq "Backup") { Update-SavesBackupView $App; return }
    $data = [string]$App.Folders.DataDir
    $title = Get-PcSetupTitleId
    $saves = if ($data -ne "") { [IO.Path]::Combine($data, $title, "saves") } else { "" }
    if ($App.El.ContainsKey("SavesPageDataPath")) {
        Set-UiPathCaption $App $App.El.SavesPageDataPath $data "Data folder ready" "Set the data folder in Settings"
    }
    if ($App.El.ContainsKey("SavesPageSavesPath")) {
        Set-UiPathCaption $App $App.El.SavesPageSavesPath $saves "Saves ready" "Saves folder unknown"
    }
    if ($App.El.ContainsKey("SavesPageSlotStatus")) {
        $story = Get-StorySaveSlots $saves
        $App.El.SavesPageSlotStatus.Text = if ([int]$story.Slots -le 0) {
            "No story save slots in this install yet."
        } else {
            $when = if ($null -ne $story.Newest) { ([datetime]$story.Newest).ToLocalTime().ToString("yyyy-MM-dd HH:mm") } else { "unknown" }
            "{0} story saves  {1}  newest {2}" -f [int]$story.Slots, (Get-Dot), $when
        }
    }
    if ([bool]$App.Headless) { Update-PcSetupSavePicker $App } else { Start-UiSaveSourcesLoad $App }
    if ($Part -eq "All") { Update-SavesBackupView $App }
}

function Update-SavesBackupView($App) {
    if ($App.El.ContainsKey("BackupOn")) {
        $App.Loading = $true
        try {
            $App.El.BackupOn.IsChecked = [bool]$App.Settings.BackupOn
            $App.El.BackupKeep.Text = [string]$App.Settings.BackupKeep
            $App.El.BackupKeep.IsEnabled = [bool]$App.Settings.BackupOn
        } finally { $App.Loading = $false }
        Update-BackupPicker $App
    }
}

function Invoke-UiSetupRefresh($App, $Control, $Info) {
    Start-UiPcSetupLoad $App -Force
    Set-Status $App "Refreshing PC Setup checks..." "info"
}

function Invoke-UiSetupFixOne($App, [string]$Id) {
    if ($Id -eq "") { return $null }
    if ($Id -eq "preset") {
        $facts = Get-HardwareFacts
        $rec = Get-RecommendedPcPreset ([double]$facts.VramGb)
        if ($null -eq $rec) { return "No preset change recommended for this VRAM." }
        $App.Settings.Console = [string]$rec.Console
        if ([string]$rec.Texture -ne "default") { Set-SwitchValue $App.Settings "REBAR_TEXTURE_DETAIL" "2" }
        Save-RebarSettings $App.Settings $App.SettingsPath
        Set-PlayView $App
        return "Applied recommended Series S settings for this VRAM."
    }
    $facts = Get-HardwareFacts
    $heap = 2048
    $opt = @(Get-ShaderHeapOptions (Get-Reference) $facts.VramGb) | Where-Object { $_.Recommended } | Select-Object -First 1
    if ($null -ne $opt) { $heap = [int]$opt.Mb }
    Invoke-PcSetupFix -Id $Id -Exe ([string]$App.Settings.Exe) -Root ([string]$App.Folders.Root) -HeapMb $heap -ApplyNvHeap {
        param($mb) Set-UiNvShaderHeap $App ([int]$mb)
    }
}

function Invoke-UiSetupFix($App, $Control, $Info) {
    $id = [string]$Control.Tag
    if ($id -eq "") { return }
    try {
        $msg = Invoke-UiSetupFixOne $App $id
        Update-PcSetupView $App
        Set-Status $App $msg "ok"
    } catch {
        Set-Status $App $_.Exception.Message "bad"
    }
}

function Invoke-UiSetupApplyAll($App, $Control, $Info) {
    $checks = @($App.PcSetupChecks)
    if ($checks.Count -eq 0) { $checks = @(Get-PcSetupChecks -Folders $App.Folders -Settings $App.Settings) }
    $ids = @(
        $checks |
            Where-Object { [string]$_.Fix -ne "" -and [string]$_.Status -ne "ok" } |
            ForEach-Object { [string]$_.Id } |
            Select-Object -Unique
    )
    if ($ids.Count -eq 0) {
        Set-Status $App "Nothing to fix on PC Setup." "info"
        return
    }
    $ok = New-Object System.Collections.Generic.List[string]
    $bad = New-Object System.Collections.Generic.List[string]
    foreach ($id in $ids) {
        try {
            $msg = Invoke-UiSetupFixOne $App $id
            if ([string]$msg -ne "") { [void]$ok.Add($msg) }
        } catch {
            [void]$bad.Add(("$id`: " + $_.Exception.Message))
        }
    }
    Update-PcSetupView $App
    if ($bad.Count -gt 0) {
        Set-Status $App (("Applied {0}; {1} failed: {2}" -f $ok.Count, $bad.Count, ($bad -join "; "))) "bad"
    } else {
        Set-Status $App (("Applied {0} fix(es)." -f $ok.Count)) "ok"
    }
}

function Invoke-UiSetupZipLogs($App, $Control, $Info) {
    Show-Page $App "Tools"
    if ($App.El.ContainsKey("ToolCommandPicker") -and $null -ne $App.ToolByLabel) {
        foreach ($label in @($App.ToolByLabel.Keys)) {
            $row = $App.ToolByLabel[$label]
            if ([string]$row.Name -match 'zip-logs') {
                $App.El.ToolCommandPicker.SelectedItem = $label
                break
            }
        }
    }
    Set-Status $App "Pick zip-logs on Build and Tools, then Run." "info"
}

function Invoke-UiSetupSaveRefresh($App, $Control, $Info) {
    Update-PcSetupSavePicker $App
    Set-Status $App "Looked for other install saves." "info"
}

function Invoke-UiSetupSaveBrowse($App, $Control, $Info) {
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = "Choose another install's data folder, title id folder, or saves folder"
    if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
    Update-PcSetupSavePicker $App ([string]$dlg.SelectedPath)
}

function Invoke-UiSavesPageOpen($App, $Control, $Info) {
    $saves = [IO.Path]::Combine([string]$App.Folders.DataDir, (Get-PcSetupTitleId), "saves")
    Open-UiFolder $App $saves -Create -What "saves folder"
}

function Invoke-UiSetupSaveImport($App, $Control, $Info) {
    $item = $App.El.SetupSavePicker.SelectedItem
    $src = if ($null -ne $item -and $item -is [System.Windows.Controls.ComboBoxItem]) { [string]$item.Tag } elseif ($null -ne $item) { [string]$item.DataDir } else { "" }
    if ($src -eq "") { Set-Status $App "Choose a save source first." "warn"; return }
    $dest = [string]$App.Folders.DataDir
    $srcLabel = Get-RebarPathLabel $src
    if ($srcLabel -eq "") { $srcLabel = "the chosen folder" }
    $answer = Show-RebarDialog -Title "Import saves?" -Kind "question" -Buttons @("Import", "Cancel") `
        -Message "Import story saves from $srcLabel. Current saves are backed up first." `
        -Details "$src`r`n$dest"
    if ($answer -ne "Import") { return }
    try {
        $msg = Import-PcSetupSaves $src $dest
        if ($App.El.ContainsKey("SetupSaveStatus")) { $App.El.SetupSaveStatus.Text = $msg }
        Set-Status $App $msg "ok"
    } catch {
        Set-Status $App $_.Exception.Message "bad"
    }
}

function Update-CommunityLinks($App) {
    if (-not $App.El.ContainsKey("CommunityLinkRows")) { return }
    $rowsHost = $App.El.CommunityLinkRows
    $keep = @($rowsHost.Children | Select-Object -First 1)
    $rowsHost.Children.Clear()
    foreach ($k in $keep) { [void]$rowsHost.Children.Add($k) }
    foreach ($link in @(Get-RebarCommunityLinks)) {
        $btn = New-Object System.Windows.Controls.Button
        $btn.Content = "{0}  -  {1}" -f [string]$link.Title, [string]$link.Detail
        $btn.HorizontalContentAlignment = "Left"
        $btn.Margin = New-Object System.Windows.Thickness 0, 8, 0, 0
        $btn.Padding = New-Object System.Windows.Thickness 10, 6, 10, 6
        $btn.Tag = [string]$link.Url
        $btn.ToolTip = [string]$link.Url
        Add-UiHandler $btn "Click" "Invoke-UiCommunityLink"
        [void]$rowsHost.Children.Add($btn)
    }
}

function Invoke-UiCommunityLink($App, $Control, $Info) {
    $url = [string]$Control.Tag
    if ($url -eq "") { return }
    try { Start-Process $url } catch { Set-Status $App $_.Exception.Message "bad" }
}

function Update-UpdatePanel($App) {
    if (-not $App.El.ContainsKey("UpdateCurrent")) { return }
    $info = $App.UpdateInfo
    $ver = Get-RebarVersion
    $App.El.UpdateCurrent.Text = "Installed: Rebar $ver"
    if ($App.El.ContainsKey("UpdateInstall")) {
        $canInstall = $false
        if ($null -ne $info -and [string]$info.Error -eq "" -and [bool]$info.UpdateAvailable -and [string]$info.AssetUrl -match '(?i)\.zip($|\?)') {
            $canInstall = $true
        }
        $App.El.UpdateInstall.IsEnabled = $canInstall
    }
    if ($null -eq $info) {
        $App.El.UpdateLatest.Text = "Not checked yet."
        $App.El.UpdateNotes.Text = "Checks GitHub for the latest Rebar releases."
        return
    }
    if ([string]$info.Error -ne "") {
        $App.El.UpdateLatest.Text = "Could not check: $($info.Error)"
        $App.El.UpdateNotes.Text = ""
        return
    }
    $latestTag = ""
    if ($null -ne $info.PSObject.Properties["LatestTag"]) { $latestTag = [string]$info.LatestTag }
    $tag = if ($latestTag -ne "") { $latestTag } else { [string]$info.ReleaseName }
    if ([bool]$info.UpdateAvailable) {
        $App.El.UpdateLatest.Text = "Update available: $($info.LatestVersion) ($tag)"
    } else {
        $suffix = if ($latestTag -ne "") { " / $latestTag" } else { "" }
        $App.El.UpdateLatest.Text = "Up to date (latest $($info.LatestVersion)$suffix)."
    }
    $notes = Get-RebarUpdateNotesText $info ([string]$App.AppRoot)
    if ($notes.Length -gt 280) { $notes = $notes.Substring(0, 280).Trim() + "..." }
    $App.El.UpdateNotes.Text = $notes
    Update-UiOutdatedBanner $App
}

function Start-UiUpdateCheck($App, [bool]$Quiet = $false) {
    if ([bool]$App.UpdateCheckRunning) { return }
    $App.UpdateCheckRunning = $true
    $App.UpdateCheckQuiet = $Quiet
    if (-not $Quiet) { Set-Status $App "Checking GitHub for updates..." "info" }
    [void](Start-UiJob $App "update-check" 'param($Ver) Get-RebarUpdateInfo $Ver' @((Get-RebarVersion)) "Complete-UiUpdateCheck")
}

function Complete-UiUpdateCheck($App, $Output, [string]$ErrorText) {
    $App.UpdateCheckRunning = $false
    $quiet = [bool]$App.UpdateCheckQuiet
    if ($ErrorText -ne "") {
        if (-not $quiet) { Set-Status $App "Update check failed: $ErrorText" "bad" }
        return
    }
    $info = $Output
    if ($info -is [System.Array] -and $info.Count -gt 0) { $info = $info[$info.Count - 1] }
    $App.UpdateInfo = $info
    Update-UpdatePanel $App
    if ($null -eq $info) { return }
    if ([string]$info.Error -ne "") {
        if (-not $quiet) { Set-Status $App "Update check failed: $($info.Error)" "bad" }
        return
    }
    if ([bool]$info.UpdateAvailable) {
        Set-Status $App "Rebar $($info.LatestVersion) is available." "ok"
        if ($quiet) {
            if (Test-UiIntroRunning $App) { $App.UpdateOfferPending = $true }
            else { Request-UiUpdateOffer $App }
        }
    }
    elseif (-not $quiet) { Set-Status $App "Rebar $($info.CurrentVersion) is up to date." "ok" }
}

function Test-UiUpdateInstallable($Info) {
    if ($null -eq $Info) { return $false }
    if ([string]$Info.Error -ne "") { return $false }
    if (-not [bool]$Info.UpdateAvailable) { return $false }
    return ([string]$Info.AssetUrl -match '(?i)\.zip($|\?)')
}

function Request-UiUpdateOffer($App) {
    # Startup popup: offer to install the newer GitHub release. Later leaves the banner in place.
    $App.UpdateOfferPending = $false
    if ([bool]$App.UpdateOfferShown) { return }
    if (-not (Test-UiUpdateInstallable $App.UpdateInfo)) { return }
    $App.UpdateOfferShown = $true
    $info = $App.UpdateInfo
    $ans = Show-RebarDialog -Title "Update Rebar" -Kind "question" `
        -Message "Rebar $($info.LatestVersion) is available. You have $($info.CurrentVersion)." `
        -Details "Install update downloads the latest GitHub release, extracts the zip, and installs it into $(Get-RebarInstallRoot), the same way INSTALL.bat does. An existing desktop shortcut is updated to the new build." `
        -Buttons @("Install update", "Later")
    if ($ans -eq "Install update") { Start-UiUpdateInstall $App $true }
}

function Invoke-UiUpdateCheck($App, $Control, $Info) {
    Start-UiUpdateCheck $App $false
}

function Invoke-UiUpdateInstall($App, $Control, $Info) {
    Start-UiUpdateInstall $App $false
}

function Start-UiUpdateInstall($App, [bool]$Confirmed) {
    if ([bool]$App.UpdateInstallRunning) { Set-Status $App "An update is already installing." "warn"; return }
    if ($null -eq $App.UpdateInfo) { Set-Status $App "Check for updates first." "warn"; return }
    $info = $App.UpdateInfo
    if (-not [bool]$info.UpdateAvailable) { Set-Status $App "Rebar $($info.CurrentVersion) is up to date." "ok"; return }
    if ([string]$info.AssetUrl -eq "" -or [string]$info.AssetUrl -notmatch '(?i)\.zip($|\?)') { Set-Status $App "The latest release has no zip to install." "warn"; return }
    if (-not $Confirmed) {
        $ans = Show-RebarDialog -Title "Install update" -Kind "question" `
            -Message "Install Rebar $($info.LatestVersion)?" `
            -Details "This downloads the latest release and installs it. An existing desktop shortcut is updated to the new build." `
            -Buttons @("Install", "Cancel")
        if ($ans -ne "Install") { return }
    }
    # Always ask first. A shortcut already on the desktop is not asked about: the user is told it will be updated.
    $makeShortcut = $false
    if ([string]$env:REBAR_INSTALL_NOSHORTCUT -ne "1") {
        $lnkPath = Get-RebarDesktopShortcutPath
        if ($lnkPath -ne "") {
            if ([IO.File]::Exists($lnkPath)) {
                [void](Show-RebarDialog -Title "Updating your desktop shortcut" -Kind "info" -Buttons @("OK") `
                    -Message "A Rebar shortcut is already on your desktop. It will be updated to start the new version." -Details $lnkPath)
                $makeShortcut = $true
            } else {
                $sc = Show-RebarDialog -Title "Desktop shortcut" -Kind "question" -Buttons @("Add shortcut", "No thanks") `
                    -Message "Add a Rebar shortcut to your desktop?"
                $makeShortcut = ($sc -eq "Add shortcut")
            }
        }
    }
    $App.UpdateInstallRunning = $true
    Set-Status $App "Downloading and installing Rebar $($info.LatestVersion)..." "info"
    [void](Start-UiJob $App "update-install" 'param($Info, $Shortcut) Install-RebarUpdate $Info ([bool]$Shortcut)' @($info, $makeShortcut) "Complete-UiUpdateInstall")
}

function Complete-UiUpdateInstall($App, $Output, [string]$ErrorText) {
    $App.UpdateInstallRunning = $false
    if ($ErrorText -ne "") { Set-Status $App "Update install failed: $ErrorText" "bad"; return }
    $result = $Output
    if ($result -is [System.Array] -and $result.Count -gt 0) { $result = $result[$result.Count - 1] }
    if ($null -eq $result) { Set-Status $App "Update install failed." "bad"; return }
    Set-Status $App "Installed Rebar to $($result.ExePath). Open the new build to use it." "ok"
    $shortcutNote = "Close this launcher and open the new build."
    if ($null -ne $result.PSObject.Properties["Shortcut"] -and [string]$result.Shortcut -ne "") {
        $shortcutNote = "The desktop shortcut now starts this build. Close this launcher, or open the new build now."
    }
    $ans = Show-RebarDialog -Title "Update installed" -Kind "info" -Buttons @("Open new build", "Later") `
        -Message "Rebar is installed at $($result.ExePath)." `
        -Details $shortcutNote
    if ($ans -eq "Open new build" -and -not [bool]$App.Headless) {
        try { Start-RebarInstalledBuild ([string]$result.ExePath) }
        catch { Set-Status $App $_.Exception.Message "bad" }
    }
}

function Invoke-UiUpdateOpen($App, $Control, $Info) {
    if ($null -eq $App.UpdateInfo) { Set-Status $App "Check for updates first." "warn"; return }
    try {
        Open-RebarReleasePage $App.UpdateInfo
        Set-Status $App "Opened the Rebar release page." "info"
    } catch {
        Set-Status $App $_.Exception.Message "bad"
    }
}

function Set-SettingsView($App) {
    $e = $App.El
    $s = $App.Settings
    $App.Loading = $true
    try {
        foreach ($key in Get-FolderKeys) { Set-UiFolderBox $App $e["Folder_$key"] ([string]$App.Folders[$key]) }
        $e.Evidence.IsChecked = [bool]$s.Evidence
        $e.ShotEvery.Text = [string]$s.ShotEvery
        $e.GuardOn.IsChecked = [bool]$s.GuardOn
        $e.GuardGB.Text = ([double]$s.GuardGB).ToString([Globalization.CultureInfo]::InvariantCulture)
        $e.BackupOn.IsChecked = [bool]$s.BackupOn
        $e.BackupKeep.Text = [string]$s.BackupKeep
        $e.LockList.SelectedValuePath = "Path"
        $e.LockList.ItemsSource = @(@($s.LockFiles) | ForEach-Object {
            $lockPath = [string]$_
            [pscustomobject]@{ Path = $lockPath; Label = (Get-RebarPathLabel $lockPath) }
        })
    } finally { $App.Loading = $false }
    # Evidence is written to the run folder, so it needs Save run logs (Logs page).
    $e.Evidence.IsEnabled = [bool]$s.KeepLogs
    if ($s.KeepLogs) { $e.EvidenceNeedsKeepLogs.Visibility = "Collapsed" } else { $e.EvidenceNeedsKeepLogs.Visibility = "Visible" }
    $e.ShotEvery.IsEnabled = [bool]$s.KeepLogs -and [bool]$s.Evidence
    $e.GuardGB.IsEnabled = [bool]$s.GuardOn
    $e.BackupKeep.IsEnabled = [bool]$s.BackupOn
    $saves = Get-SavesDir ([string]$App.Folders.DataDir) (Get-TitleId ([string]$App.Folders.GameDir))
    if ($saves -eq "") { Set-UiPathCaption $App $e.SavesPath "" "Saves ready" "Saves folder unknown"; $e.SavesOpen.IsEnabled = $false }
    else { Set-UiPathCaption $App $e.SavesPath $saves "Saves ready" "Saves folder unknown"; $e.SavesOpen.IsEnabled = $true }
    $e.LockProblems.Text = "Launch and preload also hold an automatic lock while running."
    $e.LockProblems.Foreground = Get-UiBrush $App "Dim"
    $e.FoldersProblems.Text = ""
    $e.FoldersProblems.Foreground = Get-UiBrush $App "Dim"
    Update-PlayFolderBoxes $App
    Update-BackupPicker $App
    Update-CommunityLinks $App
    Update-UpdatePanel $App
    Sync-UiShellPreferences $App
    Update-SocialAndStorageUi $App
}

function Invoke-UiSafetyChanged($App, $Control, $Info) {
    if ($App.Loading) { return }
    $e = $App.El
    $s = $App.Settings
    $s.Evidence = [bool]$e.Evidence.IsChecked
    $s.GuardOn = [bool]$e.GuardOn.IsChecked
    $s.BackupOn = [bool]$e.BackupOn.IsChecked
    $keep = ConvertTo-UiNumber $e.BackupKeep.Text
    if ($null -ne $keep -and $keep -eq [Math]::Floor($keep) -and $keep -ge 1 -and $keep -le 50) { $s.BackupKeep = [int]$keep }
    else { Set-Status $App "Keep '$($e.BackupKeep.Text)' backups: pick 1 to 50. Kept $($s.BackupKeep)." "warn" }
    $shot = ConvertTo-UiNumber $e.ShotEvery.Text
    if ($null -ne $shot -and $shot -eq [Math]::Floor($shot) -and $shot -ge 1 -and $shot -le 600) { $s.ShotEvery = [int]$shot }
    else { Set-Status $App "Screenshots every '$($e.ShotEvery.Text)' s: pick 1 to 600 seconds. Kept $($s.ShotEvery)." "warn" }
    $gb = ConvertTo-UiNumber $e.GuardGB.Text
    if ($null -ne $gb -and $gb -ge 0.1 -and $gb -le 16) { $s.GuardGB = [Math]::Round($gb, 2) }
    else { Set-Status $App "Memory guard '$($e.GuardGB.Text)' GB: pick 0.1 to 16 GB. Kept $($s.GuardGB)." "warn" }
    Set-SettingsView $App
    Update-Memory $App
    Save-AppSettings $App
}

function Set-LockProblem($App, [string]$Text) {
    $App.El.LockProblems.Text = $Text
    $App.El.LockProblems.Foreground = Get-UiBrush $App "Bad"
}

function Invoke-UiLockBrowse($App, $Control, $Info) {
    $pick = Get-AppOverride $App "PickFile"
    $chosen = ""
    if ($null -ne $pick) { $chosen = [string](& $pick "Lock file") }
    elseif (-not $App.Headless) {
        $dlg = New-Object Microsoft.Win32.OpenFileDialog
        $dlg.Title = "Choose a lock file"
        $dlg.CheckFileExists = $true
        $dlg.Filter = "Lock files (*.lock)|*.lock|All files (*.*)|*.*"
        if ($dlg.ShowDialog($App.Window) -eq $true) { $chosen = [string]$dlg.FileName }
    }
    if ($chosen -eq "") { return }
    $App.El.LockNew.Text = $chosen
}

function Invoke-UiLockAdd($App, $Control, $Info) {
    $path = Format-FolderPath $App.El.LockNew.Text
    $list = [string[]]@(@($App.Settings.LockFiles) | ForEach-Object { [string]$_ })
    if (-not (Test-FullFolderPath $path)) { Set-LockProblem $App "'$path' is not a full path on a drive (like C:\jobs\busy.lock)."; return }
    if (@($list | Where-Object { [string]::Equals($_, $path, [StringComparison]::OrdinalIgnoreCase) }).Count -gt 0) { Set-LockProblem $App "$(Get-RebarPathLabel $path) is already in the list."; return }
    if ($list.Count -ge (Get-MaxLockFiles)) { Set-LockProblem $App "At most $(Get-MaxLockFiles) lock files."; return }
    $App.Settings.LockFiles = [string[]]@($list + $path)
    $App.El.LockNew.Text = ""
    Save-AppSettings $App
    Set-SettingsView $App
    Update-LockState $App -Force
    Set-Status $App "Watching $(Get-RebarPathLabel $path)." "info"
}

function Invoke-UiLockRemove($App, $Control, $Info) {
    $sel = $App.El.LockList.SelectedItem
    $pick = if ($null -eq $sel) { "" } elseif ($sel -is [string]) { [string]$sel } else { [string]$sel.Path }
    if ($pick -eq "") { Set-LockProblem $App "Pick a lock file in the list first."; return }
    $App.Settings.LockFiles = [string[]]@(@($App.Settings.LockFiles) | Where-Object { [string]$_ -cne $pick } | ForEach-Object { [string]$_ })
    Save-AppSettings $App
    Set-SettingsView $App
    Update-LockState $App -Force
    Set-Status $App "No longer watching $(Get-RebarPathLabel $pick)." "info"
}

function Invoke-UiFolderBrowse($App, $Control, $Info) {
    $key = [string]$Control.Tag
    $box = $App.El["Folder_$key"]
    if ($App.Headless) { return }
    $pick = New-Object System.Windows.Forms.FolderBrowserDialog
    try {
        $pick.ShowNewFolderButton = $true
        $browseFrom = Get-UiFolderBoxPath $App $box
        if ([IO.Directory]::Exists($browseFrom)) { $pick.SelectedPath = $browseFrom }
        if ($pick.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $box.Text = $pick.SelectedPath
            if ($key -eq "GameDir") {
                if (Set-AppGameDir $App $pick.SelectedPath -AutoCheck) {
                    Set-SaveButtonState $App (Get-FoldersSaveButton $App) "ok"
                }
            } elseif ($key -eq "SourceDir") {
                if (Set-AppSourceDir $App $pick.SelectedPath) {
                    Set-SaveButtonState $App (Get-FoldersSaveButton $App) "ok"
                }
            }
        }
    } finally { $pick.Dispose() }
}

function Invoke-UiFolderOpen($App, $Control, $Info) {
    $key = [string]$Control.Tag
    $path = Get-UiFolderBoxPath $App $App.El["Folder_$key"]
    Open-UiFolder $App $path -Create:($key -in "Root", "DataDir", "CacheDir") -What "folder"
}

function Invoke-UiSavesOpen($App, $Control, $Info) {
    $saves = Get-SavesDir ([string]$App.Folders.DataDir) (Get-TitleId ([string]$App.Folders.GameDir))
    Open-UiFolder $App $saves -Create -What "saves folder"
}

function Read-FolderBoxes($App) {
    $folders = [ordered]@{}
    foreach ($key in Get-FolderKeys) { $folders[$key] = Get-UiFolderBoxPath $App $App.El["Folder_$key"] }
    Resolve-FolderDefaults $folders
}

function Invoke-UiFolderTextChanged($App, $Control, $Info) {
    if ($App.Loading) { return }
    Set-SaveButtonState $App (Get-FoldersSaveButton $App) "idle"
}

function Invoke-UiFoldersSave($App, $Control, $Info) {
    $saveBtn = Get-FoldersSaveButton $App
    $folders = Read-FolderBoxes $App
    $problems = @(Get-FolderProblems $folders)
    if ($problems.Count -gt 0) {
        $App.El.FoldersProblems.Text = $problems -join " "
        $App.El.FoldersProblems.Foreground = Get-UiBrush $App "Bad"
        Set-SaveButtonState $App $saveBtn "error"
        return
    }
    try {
        Set-AppFolders $App $folders
    } catch {
        $App.El.FoldersProblems.Text = "Could not save folders: $($_.Exception.Message)"
        $App.El.FoldersProblems.Foreground = Get-UiBrush $App "Bad"
        Set-SaveButtonState $App $saveBtn "error"
        return
    }
    Set-SaveButtonState $App $saveBtn "ok"
    Set-Status $App "Folders saved." "ok"
    if (-not $App.Headless -and (Test-ShouldAutoCheckGameFiles $App)) {
        [void](Start-UiGameCheck $App)
    }
}

function Set-AppGameDir($App, [string]$NewGameDir, [switch]$AutoCheck) {
    $clean = Format-FolderPath $NewGameDir
    if (-not (Test-FullFolderPath $clean)) {
        [void](Show-RebarDialog -Title "Not a drive path" -Kind "warn" -Message "Pick a game folder on a drive letter (like D:\Game Files).")
        return $false
    }
    $folders = [ordered]@{}
    foreach ($k in Get-FolderKeys) { $folders[$k] = $App.Folders[$k] }
    $folders.GameDir = $clean
    Set-AppFolders $App $folders
    Set-Status $App "Game folder set." "ok"
    if ($AutoCheck -and [IO.File]::Exists((Get-RebarPaths $App.Folders).GameExe)) {
        [void](Start-UiGameCheck $App)
    }
    $true
}

function Set-AppSourceDir($App, [string]$NewSourceDir) {
    $clean = Format-FolderPath $NewSourceDir
    if ($clean -eq "") {
        $folders = [ordered]@{}
        foreach ($k in Get-FolderKeys) { $folders[$k] = $App.Folders[$k] }
        $folders.SourceDir = ""
        Set-AppFolders $App $folders
        Set-Status $App "Branch folder cleared." "ok"
        return $true
    }
    if (-not (Test-FullFolderPath $clean)) {
        [void](Show-RebarDialog -Title "Not a drive path" -Kind "warn" -Message "Pick a branch folder on a drive letter (like D:\src\rebar).")
        return $false
    }
    $folders = [ordered]@{}
    foreach ($k in Get-FolderKeys) { $folders[$k] = $App.Folders[$k] }
    $folders.SourceDir = $clean
    Set-AppFolders $App $folders
    Set-Status $App "Branch folder set." "ok"
    $true
}

function Get-PlayFolderBox($App, [string]$Key) {
    $name = "PlayFolder_$Key"
    if ($App.El.ContainsKey($name)) { return $App.El[$name] }
    $null
}

function Invoke-UiPlayFolderBrowse($App, $Control, $Info) {
    $key = [string]$Control.Tag
    if ($key -eq "GameDir") { Invoke-UiPickGameDir $App -AutoCheck }
    elseif ($key -eq "SourceDir") {
        if ($App.Headless) { return }
        $pick = New-Object System.Windows.Forms.FolderBrowserDialog
        try {
            $pick.Description = "Select the branch / build folder"
            $pick.ShowNewFolderButton = $false
            if ([IO.Directory]::Exists([string]$App.Folders.SourceDir)) { $pick.SelectedPath = [string]$App.Folders.SourceDir }
            if ($pick.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { [void](Set-AppSourceDir $App $pick.SelectedPath) }
        } finally { $pick.Dispose() }
    }
}

function Invoke-UiPlayFolderOpen($App, $Control, $Info) {
    $key = [string]$Control.Tag
    if ($key -eq "GameDir") { Open-UiFolder $App ([string]$App.Folders.GameDir) -What "game folder" }
    elseif ($key -eq "SourceDir") { Open-UiFolder $App ([string]$App.Folders.SourceDir) -What "branch folder" }
}

function Invoke-UiPlayFolderCommit($App, $Control, $Info) {
    if ($App.Loading) { return }
    $key = if ($Control.Name -like "*GameDir") { "GameDir" } else { "SourceDir" }
    $path = Get-UiFolderBoxPath $App $Control
    if ($key -eq "GameDir") {
        if ($path -ne "" -and -not [string]::Equals([string]$App.Folders.GameDir, $path, [StringComparison]::OrdinalIgnoreCase)) {
            [void](Set-AppGameDir $App $path -AutoCheck)
        }
    } elseif (-not [string]::Equals([string]$App.Folders.SourceDir, $path, [StringComparison]::OrdinalIgnoreCase)) {
        [void](Set-AppSourceDir $App $path)
    }
    Update-PlayFolderBoxes $App
}

function Invoke-UiPickGameDir($App, [switch]$AutoCheck) {
    if ($App.Headless) { return }
    $pick = New-Object System.Windows.Forms.FolderBrowserDialog
    try {
        $pick.Description = "Select the game folder"
        $pick.ShowNewFolderButton = $false
        if ([IO.Directory]::Exists([string]$App.Folders.GameDir)) { $pick.SelectedPath = [string]$App.Folders.GameDir }
        if ($pick.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            [void](Set-AppGameDir $App $pick.SelectedPath -AutoCheck:$AutoCheck)
        }
    } finally { $pick.Dispose() }
}

function Invoke-UiCheckBrowseGame($App, $Control, $Info) { Invoke-UiPickGameDir $App -AutoCheck }
function Invoke-UiPreloadBrowseGame($App, $Control, $Info) { Invoke-UiPickGameDir $App -AutoCheck }

function Set-AppFolders($App, $Folders, [switch]$ReloadSettings) {
    # Saves the folders and refreshes everything that follows from them. The settings move to a
    # new work folder as they are, unless -ReloadSettings reads the ones already there.
    $oldSource = [string]$App.Folders.SourceDir
    $newSource = [string]$Folders.SourceDir
    $rootChanged = -not [string]::Equals([string]$App.Folders.Root, [string]$Folders.Root, [StringComparison]::OrdinalIgnoreCase)
    $sourceChanged = -not [string]::Equals($oldSource, $newSource, [StringComparison]::OrdinalIgnoreCase)
    if (-not $ReloadSettings) { Read-PlayView $App; Read-SwitchGrid $App }
    Save-RebarFolders $Folders $App.FoldersPath
    $App.Folders = $Folders
    if ($ReloadSettings -and $rootChanged) {
        Import-AppSettings $App
        Set-PlayView $App
        Set-SwitchGrid $App
    } else {
        Save-AppSettings $App
    }
    $autoSelect = ""
    if ($sourceChanged -and $newSource -ne "") {
        $curExe = [string]$App.Settings.Exe
        $fromOldSource = ($oldSource -ne "" -and $curExe.StartsWith($oldSource.TrimEnd("\") + "\", [StringComparison]::OrdinalIgnoreCase))
        if ($curExe -eq "" -or -not [IO.File]::Exists($curExe) -or $fromOldSource) {
            foreach ($prof in "diag", "release") {
                foreach ($exeName in (Get-BuildExeNames)) {
                    $cand = [IO.Path]::Combine($newSource, "target", $prof, $exeName)
                    if ([IO.File]::Exists($cand)) { $autoSelect = $cand; $App.Settings.Exe = $cand; Save-AppSettings $App; break }
                }
                if ($autoSelect -ne "") { break }
            }
        }
    }
    $App.CheckCache = Read-GameCheckCache (Get-GameCheckCachePath $App.Folders)
    $App.CheckResult = $null
    $App.CheckError = ""
    Update-PlayFolderBoxes $App
    Set-SettingsView $App
    Update-BuildList $App $autoSelect
    Set-CheckView $App
    Update-GameFilesStatus $App
    Update-ShaderStatus $App
    Update-ToolsView $App
    Update-LogsDirBox $App
    Update-LogsView $App
}

# ---------------------------------------------------------------- Settings: the switch grid

function Set-SwitchGrid($App) {
    $App.Loading = $true
    try {
        $t = $App.SwitchTable
        $t.DefaultView.RowFilter = ""
        $t.Rows.Clear()
        foreach ($row in @($App.Settings.Switches)) { [void]$t.Rows.Add([string]$row.Name, [string]$row.Value, (Get-UiSwitchLabel ([string]$row.Name))) }
        $t.AcceptChanges()
    } finally { $App.Loading = $false }
    Apply-SwitchGridFilter $App
    Update-SwitchProblems $App
}

function Read-SwitchGrid($App) {
    # The grid's rows into Settings.Switches (pending cell edits committed first).
    $grid = $App.El.SwitchGrid
    try { [void]$grid.CommitEdit(); [void]$grid.CommitEdit() } catch [System.InvalidOperationException] { }   # nothing was being edited
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($r in $App.SwitchTable.Rows) {
        if ($r.RowState -eq [System.Data.DataRowState]::Deleted -or $r.RowState -eq [System.Data.DataRowState]::Detached) { continue }
        $rows.Add((New-SwitchRow ([string]$r["Name"]) ([string]$r["Value"])))
    }
    $App.Settings.Switches = $rows.ToArray()
}

function Update-SwitchProblems($App) {
    $problems = @(Get-SettingsProblems $App.Settings | Where-Object { $_ -like "Switch row*" })
    $e = $App.El
    if ($problems.Count -eq 0) { $e.SwitchProblems.Visibility = "Collapsed" }
    else { $e.SwitchProblems.Text = $problems -join "`n"; $e.SwitchProblems.Visibility = "Visible" }
    Update-PlayDerived $App
    Update-StemBlurb $App
}

function Invoke-UiSwitchRowsChanged($App, $Control, $Info) {
    if ($App.Loading -or -not $App.Ready) { return }
    Read-SwitchGrid $App
    Update-SwitchGridLabels $App
    Update-SwitchProblems $App
    Save-AppSettings $App
}

function Invoke-UiSwitchAdd($App, $Control, $Info) {
    [void]$App.SwitchTable.Rows.Add("REBAR_", "", "")
    $grid = $App.El.SwitchGrid
    $last = $grid.Items[$grid.Items.Count - 1]
    $grid.SelectedItem = $last
    $grid.ScrollIntoView($last)
}

function Invoke-UiSwitchRemove($App, $Control, $Info) {
    $picked = @($App.El.SwitchGrid.SelectedItems)
    foreach ($item in $picked) { if ($item -is [System.Data.DataRowView]) { $item.Row.Delete() } }
    Read-SwitchGrid $App
    Update-SwitchProblems $App
    Save-AppSettings $App
}

function Invoke-UiSwitchReset($App, $Control, $Info) {
    Read-SwitchGrid $App
    $preset = [string]$App.Settings.Preset
    $custom = @(Get-CustomSwitchRows $App.Settings)
    if ($custom.Count -gt 0) {
        $answer = Show-RebarDialog -Title "Reset to '$preset'?" -Kind "question" -Buttons @("Reset", "Cancel") `
            -Message "This puts back the preset's switches, console and ray tracing, and drops these row(s):" `
            -Details (($custom | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join "`r`n")
        if ($answer -ne "Reset") { return }
    }
    Set-SettingsPreset -Settings $App.Settings -Preset $preset
    Set-PlayView $App
    Set-SwitchGrid $App
    Save-AppSettings $App
    Set-Status $App "Switches reset to '$preset'." "info"
}

function Get-StemFilterState($App) {
    $filter = ""
    $tier = "all"
    if ($App.El.ContainsKey("StemFilter")) { $filter = [string]$App.El.StemFilter.Text }
    if ($App.El.ContainsKey("StemTier") -and $null -ne $App.El.StemTier.SelectedItem) {
        $tier = [string]$App.El.StemTier.SelectedItem
    }
    [pscustomobject]@{ Filter = $filter; Tier = $tier }
}

function Apply-SwitchGridFilter($App) {
    # Narrow the grid's DefaultView; DataTable.Rows (and Read-SwitchGrid) keep every switch.
    if ($null -eq $App.SwitchTable) { return }
    $state = Get-StemFilterState $App
    $matched = @(Get-FilteredSwitchRows $App.Settings $state.Filter $state.Tier)
    $App.SwitchTable.DefaultView.RowFilter = Get-SwitchGridRowFilter $matched $state.Filter $state.Tier
    if ($matched.Count -eq 0) { return }
    $grid = $App.El.SwitchGrid
    if ($null -eq $grid -or $grid.Items.Count -eq 0) { return }
    $first = $grid.Items[0]
    if ($null -eq $grid.SelectedItem -or -not ($grid.Items.Contains($grid.SelectedItem))) {
        $grid.SelectedItem = $first
    }
    try { $grid.ScrollIntoView($grid.SelectedItem) } catch { try { $grid.ScrollIntoView($first) } catch { } }
}

function Update-StemBlurb($App) {
    if (-not $App.El.ContainsKey("StemBlurb")) { return }
    $grid = $App.El.SwitchGrid
    $name = ""
    if ($null -ne $grid.SelectedItem -and $grid.SelectedItem -is [System.Data.DataRowView]) {
        $name = [string]$grid.SelectedItem["Name"]
    }
    $text = ""
    if ($name -ne "") {
        $info = Get-StemInfo $name
        if ($null -eq $info) {
            $text = "$name - not in catalog stems (custom --set)."
        } else {
            $lock = ""
            if ([bool](Get-CatalogProp $info "bar_lock" $false)) { $lock = " [BAR LOCK]" }
            $stemName = [string](Get-CatalogProp $info "name" $name)
            $tier = [string](Get-CatalogProp $info "tier" "")
            $blurb = [string](Get-CatalogProp $info "blurb" "")
            $shape = [string](Get-CatalogProp $info "shape" "")
            $parts = @($stemName)
            if ($tier -ne "") { $parts += $tier }
            $head = ($parts -join " / ") + $lock
            $tail = ""
            if ($blurb -ne "" -and $shape -ne "") { $tail = " - $blurb ($shape)" }
            elseif ($blurb -ne "") { $tail = " - $blurb" }
            elseif ($shape -ne "") { $tail = " ($shape)" }
            $text = $head + $tail
        }
    }
    $state = Get-StemFilterState $App
    if ($state.Filter -ne "" -or $state.Tier -ne "all") {
        $matched = @(Get-FilteredSwitchRows $App.Settings $state.Filter $state.Tier)
        $locks = @($matched | Where-Object { $i = Get-StemInfo $_.Name; $null -ne $i -and [bool](Get-CatalogProp $i "bar_lock" $false) }).Count
        $extra = "Showing $($matched.Count) matching row(s)"
        if ($locks -gt 0) { $extra += " ($locks BAR-lock)." }
        else { $extra += "." }
        if ($text -eq "") { $text = $extra }
        else { $text = "$text  |  $extra" }
    }
    $App.El.StemBlurb.Text = $text
}

function Invoke-UiStemFilterChanged($App, $Control, $Info) {
    if ($App.Loading -or -not $App.Ready) { return }
    try { Read-SwitchGrid $App } catch { }
    Apply-SwitchGridFilter $App
    Update-StemBlurb $App
}

function Invoke-UiSwitchImport($App, $Control, $Info) {
    if ($App.Headless) { return }
    $pick = New-Object Microsoft.Win32.OpenFileDialog
    $pick.Title = "Import rebar-settings.txt"
    $pick.Filter = "Settings text (*.txt)|*.txt|All files (*.*)|*.*"
    $pick.CheckFileExists = $true
    if ($pick.ShowDialog($App.Window) -ne $true) { return }
    try {
        $rows = @(Import-SettingsTxt $pick.FileName)
    } catch {
        [void](Show-RebarDialog -Title "Import failed" -Kind "error" -Message $_.Exception.Message)
        return
    }
    if ($rows.Count -eq 0) {
        [void](Show-RebarDialog -Title "Nothing to import" -Kind "warn" -Message "No REBAR_* lines found in that file.")
        return
    }
    $locks = @($rows | Where-Object { $i = Get-StemInfo $_.Name; $null -ne $i -and [bool](Get-CatalogProp $i "bar_lock" $false) })
    if ($locks.Count -gt 0) {
        $answer = Show-RebarDialog -Title "BAR-lock stems in import" -Kind "warn" -Buttons @("Import anyway", "Cancel") `
            -Message "These stems fight CARD_POOLS / ReBar defaults under Rebar:" `
            -Details (($locks | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join "`r`n")
        if ($answer -ne "Import anyway") { return }
    }
    Read-SwitchGrid $App
    $table = Get-GridTable $App.Settings
    foreach ($r in $rows) { $table[[string]$r.Name] = [string]$r.Value }
    $App.Settings.Switches = ConvertTo-SwitchRows $table
    Set-SwitchGrid $App
    Save-AppSettings $App
    Set-Status $App "Imported $($rows.Count) switch(es) from settings.txt." "ok"
}

function Invoke-UiSwitchExport($App, $Control, $Info) {
    if ($App.Headless) { return }
    Read-SwitchGrid $App
    $pick = New-Object Microsoft.Win32.SaveFileDialog
    $pick.Title = "Export switch preset"
    $pick.Filter = "JSON preset (*.json)|*.json"
    $pick.FileName = "rebar-preset.json"
    if ($pick.ShowDialog($App.Window) -ne $true) { return }
    try {
        Export-SwitchPresetJson $App.Settings $pick.FileName
        Set-Status $App "Exported preset to $($pick.FileName)." "ok"
    } catch {
        [void](Show-RebarDialog -Title "Export failed" -Kind "error" -Message $_.Exception.Message)
    }
}

function Update-BackupPicker($App) {
    if (-not $App.El.ContainsKey("BackupPicker")) { return }
    $dir = (Get-RebarPaths $App.Folders).BackupsDir
    $items = @(Get-SaveBackups $dir | ForEach-Object { $_.Name })
    if ($items.Count -gt 0) {
        $App.El.BackupPicker.ItemsSource = $items
        $App.El.BackupPicker.SelectedIndex = 0
        if ($App.El.ContainsKey("BackupRestore")) { $App.El.BackupRestore.IsEnabled = $true }
    } else {
        $App.El.BackupPicker.ItemsSource = @("No automatic backups yet")
        $App.El.BackupPicker.SelectedIndex = 0
        if ($App.El.ContainsKey("BackupRestore")) { $App.El.BackupRestore.IsEnabled = $false }
    }
}

function Invoke-UiBackupRestore($App, $Control, $Info) {
    if (-not $App.El.ContainsKey("BackupPicker")) { return }
    $name = [string]$App.El.BackupPicker.SelectedItem
    if ($name -eq "" -or $name -eq "No automatic backups yet") {
        Update-BackupPicker $App
        $name = [string]$App.El.BackupPicker.SelectedItem
    }
    if ($name -eq "" -or $name -eq "No automatic backups yet") {
        [void](Show-RebarDialog -Title "No backups" -Kind "warn" -Message "No automatic save backups found yet. Launch once with backups enabled to create one.")
        return
    }
    $backupDir = [IO.Path]::Combine((Get-RebarPaths $App.Folders).BackupsDir, $name)
    $saves = Get-SavesDir ([string]$App.Folders.DataDir) (Get-TitleId ([string]$App.Folders.GameDir))
    $answer = Show-RebarDialog -Title "Restore saves from ${name}?" -Kind "question" -Buttons @("Restore", "Cancel") `
        -Message "Overwrites files in the live saves folder. Close the game first." `
        -Details "From: $backupDir`r`nTo: $saves"
    if ($answer -ne "Restore") { return }
    try {
        $msg = Restore-SaveBackup -BackupDir $backupDir -SavesDir $saves
        Set-Status $App $msg "ok"
        [void](Show-RebarDialog -Title "Restored" -Kind "info" -Message $msg)
    } catch {
        [void](Show-RebarDialog -Title "Restore failed" -Kind "error" -Message $_.Exception.Message)
    }
}

function Invoke-UiZipBugReport($App, $Control, $Info) {
    $dir = ""
    try { $dir = Get-SelectedRunDir $App } catch { $dir = "" }
    if ($dir -eq "") {
        try { $dir = Get-LastRunDir (Get-RunsDir $App.Folders $App.Settings) } catch { $dir = "" }
    }
    $dest = $App.BundleDir
    if ([string]$dest -eq "") { $dest = [Environment]::GetFolderPath("Desktop") }
    try {
        $zip = New-BugReportZip -RunDir $dir -Folders $App.Folders -DestinationDir $dest
        Set-Status $App "Bug zip: $zip" "ok"
        if (-not $App.Headless) {
            [void](Show-RebarDialog -Title "Bug zip written" -Kind "info" -Message $zip)
            try { Start-Process explorer.exe "/select,`"$zip`"" } catch { }
        }
    } catch {
        [void](Show-RebarDialog -Title "Bug zip failed" -Kind "error" -Message $_.Exception.Message)
    }
}

# ---------------------------------------------------------------- headless renders

function Invoke-UiPump($Element) {
    # Lets WPF finish layout, bindings and zero-length animations before a render.
    $Element.Dispatcher.Invoke([action] { }, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle)
}

function Save-UiShot($Element, [string]$Path, [double]$Width = 1120, [double]$Height = 740, [double]$Scale = 1.0) {
    # Renders $Element (not inside a shown window) at Width x Height device-independent pixels to
    # a PNG; Scale 1.5 is a 150% display.
    $Element.Measure((New-Object System.Windows.Size $Width, $Height))
    $Element.Arrange((New-Object System.Windows.Rect 0, 0, $Width, $Height))
    $Element.UpdateLayout()
    Invoke-UiPump $Element
    $Element.UpdateLayout()
    $bmp = New-Object System.Windows.Media.Imaging.RenderTargetBitmap ([int][Math]::Round($Width * $Scale)), ([int][Math]::Round($Height * $Scale)), (96 * $Scale), (96 * $Scale), ([System.Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($Element)
    $png = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $png.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bmp))
    $stream = [IO.File]::Create($Path)
    try { $png.Save($stream) } finally { $stream.Dispose() }
    $Path
}

function Save-RebarShots($App, [string]$Dir) {
    # Every page and a dialog as PNG files in $Dir, from a headless window.
    # The window is never shown: Root is taken out of it and rendered on its own.
    if ([string]::IsNullOrWhiteSpace($Dir)) { throw "Save-RebarShots needs a non-empty directory." }
    [void][IO.Directory]::CreateDirectory($Dir)
    if ($null -ne $App.Window.Content) { $App.Window.Content = $null }
    $files = New-Object System.Collections.Generic.List[string]
    foreach ($page in (Get-PageNames).Keys) {
        Show-Page $App $page
        $files.Add((Save-UiShot $App.Root ([IO.Path]::Combine($Dir, "page-$($page.ToLowerInvariant()).png"))))
    }
    # Settings is taller than the window: its lower half too.
    Show-Page $App "Settings"
    $settingsScroll = if ($App.El.ContainsKey("PageSettingsScroll")) { $App.El.PageSettingsScroll } else { $App.El.PageSettings }
    $settingsScroll.ScrollToEnd()
    $files.Add((Save-UiShot $App.Root ([IO.Path]::Combine($Dir, "page-settings-end.png"))))
    $settingsScroll.ScrollToHome()
    Show-Page $App "Play"
    $files.Add((Save-UiShot $App.Root ([IO.Path]::Combine($Dir, "page-play-150.png")) -Scale 1.5))
    $dlg = New-RebarDialogWindow -Title "Your game files differ" -Kind "warn" -Buttons @("Launch anyway", "Cancel") `
        -Message "Checked 18 files against 1.0.2.1: 1 different. Launch is not blocked, but results may differ from the reference build." `
        -Details "DIFFERENT  example.dll  hash differs"
    $dlg.Window.Content = $null
    $dlg.Root.Measure((New-Object System.Windows.Size 580, ([double]::PositiveInfinity)))
    $files.Add((Save-UiShot $dlg.Root ([IO.Path]::Combine($Dir, "dialog.png")) 580 ([Math]::Ceiling($dlg.Root.DesiredSize.Height))))
    $files.ToArray()
}
