# lib/Bindings.ps1: Pure-vodka bindings.ini parser, writer, and visual Keybindings & MnK Editor
# matching crates/rebar-hle/src/modules/gameinput/mnk.rs (DEFAULT_BINDINGS_INI & CONTROLS).
# Pure PowerShell 5.1, ASCII only.

function Get-VodkaBindingActions {
    @(
        [pscustomobject]@{ Key = "MoveUp";               Group = "Movement"; Default = "W";               Label = "Move Forward" }
        [pscustomobject]@{ Key = "MoveDown";             Group = "Movement"; Default = "S";               Label = "Move Back" }
        [pscustomobject]@{ Key = "MoveLeft";             Group = "Movement"; Default = "A";               Label = "Move Left" }
        [pscustomobject]@{ Key = "MoveRight";            Group = "Movement"; Default = "D";               Label = "Move Right" }
        [pscustomobject]@{ Key = "Sprint";               Group = "Movement"; Default = "none";            Label = "Dedicated Auto-Sprint" }
        [pscustomobject]@{ Key = "Walk";                 Group = "Movement"; Default = "none";            Label = "Slow Walk (hold)" }
        [pscustomobject]@{ Key = "RT";                   Group = "Combat";   Default = "Mouse1";          Label = "Fire / Accelerate (RT)" }
        [pscustomobject]@{ Key = "LT";                   Group = "Combat";   Default = "Mouse2";          Label = "Aim / Brake (LT)" }
        [pscustomobject]@{ Key = "A";                    Group = "Actions";  Default = "Shift, Enter";    Label = "Sprint / Confirm (A)" }
        [pscustomobject]@{ Key = "B";                    Group = "Actions";  Default = "R, Backspace";    Label = "Reload / Cancel (B)" }
        [pscustomobject]@{ Key = "X";                    Group = "Actions";  Default = "Space, X";        Label = "Jump / Climb (X)" }
        [pscustomobject]@{ Key = "Y";                    Group = "Actions";  Default = "F";               Label = "Enter Vehicle (Y)" }
        [pscustomobject]@{ Key = "LB";                   Group = "Actions";  Default = "Tab";             Label = "Weapon Wheel (LB)" }
        [pscustomobject]@{ Key = "RB";                   Group = "Actions";  Default = "Q, Mouse5";       Label = "Cover (RB)" }
        [pscustomobject]@{ Key = "LS";                   Group = "Actions";  Default = "Ctrl";            Label = "Crouch / Stealth (LS)" }
        [pscustomobject]@{ Key = "RS";                   Group = "Actions";  Default = "C, Mouse3";       Label = "Look Behind / Special (RS)" }
        [pscustomobject]@{ Key = "Focus";                Group = "Actions";  Default = "CapsLock, Mouse4";Label = "Focus / Special Ability" }
        [pscustomobject]@{ Key = "QuickThrow";           Group = "Combat";   Default = "G";               Label = "Quick Throw" }
        [pscustomobject]@{ Key = "SwitchShoulder";       Group = "Combat";   Default = "X";               Label = "Switch Shoulder" }
        [pscustomobject]@{ Key = "Dive";                 Group = "Actions";  Default = "Ctrl";            Label = "Dive" }
        [pscustomobject]@{ Key = "Headlights";           Group = "Vehicle";  Default = "H";               Label = "Headlights" }
        [pscustomobject]@{ Key = "Horn";                 Group = "Vehicle";  Default = "N";               Label = "Horn" }
        [pscustomobject]@{ Key = "Handbrake";            Group = "Vehicle";  Default = "Space";           Label = "Handbrake" }
        [pscustomobject]@{ Key = "VehicleAim";           Group = "Vehicle";  Default = "Mouse2";          Label = "Vehicle Aim" }
        [pscustomobject]@{ Key = "AircraftYawLeft";      Group = "Vehicle";  Default = "Q";               Label = "Aircraft Yaw Left" }
        [pscustomobject]@{ Key = "AircraftYawRight";     Group = "Vehicle";  Default = "E";               Label = "Aircraft Yaw Right" }
        [pscustomobject]@{ Key = "AircraftRollLeft";     Group = "Vehicle";  Default = "none";            Label = "Aircraft Roll Left" }
        [pscustomobject]@{ Key = "AircraftRollRight";    Group = "Vehicle";  Default = "none";            Label = "Aircraft Roll Right" }
        [pscustomobject]@{ Key = "AircraftFire";         Group = "Vehicle";  Default = "none";            Label = "Aircraft Fire Override" }
        [pscustomobject]@{ Key = "AircraftPitchForward"; Group = "Vehicle";  Default = "Shift";           Label = "Aircraft Pitch Forward" }
        [pscustomobject]@{ Key = "AircraftPitchBack";    Group = "Vehicle";  Default = "Ctrl";            Label = "Aircraft Pitch Back" }
        [pscustomobject]@{ Key = "AircraftGear";         Group = "Vehicle";  Default = "G";               Label = "Aircraft Landing Gear" }
        [pscustomobject]@{ Key = "Menu";                 Group = "UI";       Default = "Esc";             Label = "Pause Menu" }
        [pscustomobject]@{ Key = "View";                 Group = "UI";       Default = "V";               Label = "Camera View" }
        [pscustomobject]@{ Key = "DpadUp";               Group = "UI";       Default = "Up";              Label = "Phone / D-Pad Up" }
        [pscustomobject]@{ Key = "DpadDown";             Group = "UI";       Default = "Down";            Label = "D-Pad Down" }
        [pscustomobject]@{ Key = "DpadLeft";             Group = "UI";       Default = "Left";            Label = "D-Pad Left" }
        [pscustomobject]@{ Key = "DpadRight";            Group = "UI";       Default = "E, Right";        Label = "Interact / D-Pad Right" }
    )
}

function Get-DefaultVodkaBindings {
    $map = [ordered]@{
        Enabled           = "1"
        Sensitivity       = "0.135"
        NativeAim         = "1"
        AimSensitivity    = "0.0015"
        InvertY           = "0"
        MenuMouse         = "1"
        Prompts           = "auto"
        AutoPadLayout     = "1"
        KeyboardDriving   = "1"
        VehicleAutoCenter = "auto"
        NativeActions     = "1"
        AircraftBumperYaw = "0"
        AircraftTenkeyless = "0"
        WalkScale         = "0.3"
        WheelWeaponSwitch = "1"
        SprintMode        = "tap"
        RightStickMouse   = "Alt"
    }
    foreach ($a in @(Get-VodkaBindingActions)) { $map[$a.Key] = $a.Default }
    $map
}

function Read-VodkaBindingsIni([string]$Path) {
    $map = Get-DefaultVodkaBindings
    $rawLines = New-Object System.Collections.Generic.List[string]
    if ([string]::IsNullOrWhiteSpace($Path) -or -not [IO.File]::Exists($Path)) {
        return [pscustomobject]@{ Path = $Path; Exists = $false; Values = $map; RawLines = @() }
    }
    foreach ($line in @([IO.File]::ReadAllLines($Path, [System.Text.Encoding]::UTF8))) {
        $rawLines.Add($line)
        $t = $line.Trim()
        if ($t -eq "" -or $t.StartsWith("#") -or $t.StartsWith(";") -or $t.StartsWith("[")) { continue }
        $eq = $t.IndexOf("=")
        if ($eq -le 0) { continue }
        $k = $t.Substring(0, $eq).Trim()
        $v = $t.Substring($eq + 1).Trim()
        if ($k -ieq "MouseSensitivity") { $k = "AimSensitivity" }
        if ($k -ieq "vehicle_auto_center") { $k = "VehicleAutoCenter" }
        if ($k -ieq "AircraftPitchDown") { $k = "AircraftPitchForward" }
        if ($k -ieq "AircraftPitchUp") { $k = "AircraftPitchBack" }
        $matched = $null
        foreach ($ek in @($map.Keys)) {
            if ($ek.Equals($k, [StringComparison]::OrdinalIgnoreCase)) { $matched = $ek; break }
        }
        if ($null -ne $matched) { $map[$matched] = $v } else { $map[$k] = $v }
    }
    [pscustomobject]@{ Path = $Path; Exists = $true; Values = $map; RawLines = $rawLines.ToArray() }
}

function Write-VodkaBindingsIni([string]$Path, $Values) {
    if ([string]::IsNullOrWhiteSpace($Path)) { throw "No bindings.ini path provided." }
    $dir = [IO.Path]::GetDirectoryName($Path)
    if ($dir -and -not [IO.Directory]::Exists($dir)) { [void][IO.Directory]::CreateDirectory($dir) }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("# Rebar pure-vodka bindings.ini (live-reloads on save or F10 -> Controls)")
    foreach ($k in @($Values.Keys)) {
        [void]$sb.AppendLine("$k = $($Values[$k])")
    }
    $tmp = "$Path.tmp-$PID"
    [IO.File]::WriteAllText($tmp, $sb.ToString(), (New-Object System.Text.UTF8Encoding $false))
    if ([IO.File]::Exists($Path)) { [IO.File]::Replace($tmp, $Path, [NullString]::Value) } else { [IO.File]::Move($tmp, $Path) }
    $Path
}

function Convert-WpfKeyToVodkaToken([string]$WpfKeyName) {
    switch ($WpfKeyName) {
        "LeftShift"   { "Shift" }
        "RightShift"  { "Shift" }
        "LeftCtrl"    { "Ctrl" }
        "RightCtrl"   { "Ctrl" }
        "LeftAlt"     { "Alt" }
        "RightAlt"    { "Alt" }
        "Escape"      { "Esc" }
        "Return"      { "Enter" }
        "Back"        { "Backspace" }
        "Capital"     { "CapsLock" }
        "Space"       { "Space" }
        "Tab"         { "Tab" }
        "Up"          { "Up" }
        "Down"        { "Down" }
        "Left"        { "Left" }
        "Right"       { "Right" }
        default {
            if ($WpfKeyName -match '^D(\d)$') { return $Matches[1] }
            $WpfKeyName
        }
    }
}

function Resolve-BindingsIniPath($App) {
    $tab = Get-GridTable $App.Settings
    if ($tab.Contains("REBAR_BINDINGS_PATH") -and [string]$tab["REBAR_BINDINGS_PATH"] -ne "") {
        return [string]$tab["REBAR_BINDINGS_PATH"]
    }
    if ([string]$App.Folders.DataDir -ne "") {
        return [IO.Path]::Combine([string]$App.Folders.DataDir, "bindings.ini")
    }
    [IO.Path]::Combine((Get-RebarHomeDir), "bindings.ini")
}

function Show-VodkaKeyRecorderModal($Owner, [string]$ActionLabel) {
    $win = New-Object System.Windows.Window
    $win.Title = "Record Key - $ActionLabel"
    $win.Width = 380; $win.Height = 160
    $win.WindowStartupLocation = [System.Windows.WindowStartupLocation]::CenterOwner
    if ($null -ne $Owner) { $win.Owner = $Owner }
    $win.ResizeMode = [System.Windows.ResizeMode]::NoResize
    $win.Background = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromRgb(0x18, 0x12, 0x28))
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text = "Press any keyboard key or mouse button for '$ActionLabel'...`r`n(Click Clear to set 'none', or press Escape to cancel.)"
    $tb.Foreground = [System.Windows.Media.Brushes]::White
    $tb.TextWrapping = [System.Windows.TextWrapping]::Wrap
    $tb.Margin = New-Object System.Windows.Thickness(18)
    $tb.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    $win.Content = $tb
    $script:RecordedBindingToken = ""
    $win.add_PreviewKeyDown({
        param($s, $ev)
        $k = if ($ev.Key -eq [System.Windows.Input.Key]::System) { $ev.SystemKey } else { $ev.Key }
        if ($k -eq [System.Windows.Input.Key]::Escape) { $script:RecordedBindingToken = ""; $s.Close(); $ev.Handled = $true; return }
        $script:RecordedBindingToken = Convert-WpfKeyToVodkaToken ($k.ToString())
        $s.Close()
        $ev.Handled = $true
    })
    $win.add_PreviewMouseDown({
        param($s, $ev)
        $tok = switch ($ev.ChangedButton.ToString()) {
            "Left"     { "Mouse1" }
            "Right"    { "Mouse2" }
            "Middle"   { "Mouse3" }
            "XButton1" { "Mouse4" }
            "XButton2" { "Mouse5" }
            default    { "" }
        }
        if ($tok -ne "") { $script:RecordedBindingToken = $tok; $s.Close(); $ev.Handled = $true }
    })
    [void]$win.ShowDialog()
    $script:RecordedBindingToken
}

function Show-BindingsEditorDialog($App) {
    $path = Resolve-BindingsIniPath $App
    $rec = Read-VodkaBindingsIni $path
    $vals = $rec.Values

    $win = New-Object System.Windows.Window
    $win.Title = "Visual Keybindings & Controls Editor"
    $win.Width = 760; $win.Height = 620
    $win.WindowStartupLocation = [System.Windows.WindowStartupLocation]::CenterOwner
    if ($null -ne $App.Window) { $win.Owner = $App.Window }
    $win.Background = Get-UiBrush $App "Night"
    $win.Foreground = Get-UiBrush $App "Text"

    $dock = New-Object System.Windows.Controls.DockPanel
    $dock.Margin = New-Object System.Windows.Thickness(16)

    $footer = New-Object System.Windows.Controls.StackPanel
    $footer.Orientation = [System.Windows.Controls.Orientation]::Horizontal
    $footer.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Right
    $footer.Margin = New-Object System.Windows.Thickness(0, 12, 0, 0)
    [System.Windows.Controls.DockPanel]::SetDock($footer, [System.Windows.Controls.Dock]::Bottom)
    $bReset = New-Object System.Windows.Controls.Button; $bReset.Content = "Reset Defaults"; $bReset.Height = 30; $bReset.Padding = New-Object System.Windows.Thickness(12, 0, 12, 0); $bReset.Margin = New-Object System.Windows.Thickness(0, 0, 8, 0)
    $bSave = New-Object System.Windows.Controls.Button; $bSave.Content = "Save Keybindings"; $bSave.Height = 30; $bSave.Padding = New-Object System.Windows.Thickness(14, 0, 14, 0); $bSave.Margin = New-Object System.Windows.Thickness(0, 0, 8, 0)
    $bClose = New-Object System.Windows.Controls.Button; $bClose.Content = "Close"; $bClose.Height = 30; $bClose.Padding = New-Object System.Windows.Thickness(12, 0, 12, 0)
    [void]$footer.Children.Add($bReset); [void]$footer.Children.Add($bSave); [void]$footer.Children.Add($bClose)
    [void]$dock.Children.Add($footer)

    $hdr = New-Object System.Windows.Controls.TextBlock
    $hdr.Text = "Changes apply immediately and live-reload in-game when saved."
    $hdr.Foreground = Get-UiBrush $App "Dim"
    $hdr.Margin = New-Object System.Windows.Thickness(0, 0, 0, 10)
    [System.Windows.Controls.DockPanel]::SetDock($hdr, [System.Windows.Controls.Dock]::Top)
    [void]$dock.Children.Add($hdr)

    $scroll = New-Object System.Windows.Controls.ScrollViewer
    $scroll.VerticalScrollBarVisibility = [System.Windows.Controls.ScrollBarVisibility]::Auto
    $sp = New-Object System.Windows.Controls.StackPanel

    $boxes = @{}
    # Scalar MnK rows vodka's Controls and Key bindings pages expose.
    $scalarRows = @(
        [pscustomobject]@{ Key = "Enabled"; Label = "Mouse and keyboard pad" },
        [pscustomobject]@{ Key = "NativeAim"; Label = "Raw mouse aim" },
        [pscustomobject]@{ Key = "AimSensitivity"; Label = "Aim sensitivity" },
        [pscustomobject]@{ Key = "Sensitivity"; Label = "Weapon wheel sensitivity" },
        [pscustomobject]@{ Key = "InvertY"; Label = "Invert Y axis" },
        [pscustomobject]@{ Key = "MenuMouse"; Label = "Mouse cursor in menus" },
        [pscustomobject]@{ Key = "WheelWeaponSwitch"; Label = "Scroll wheel switches weapons" },
        [pscustomobject]@{ Key = "Prompts"; Label = "Button icons" },
        [pscustomobject]@{ Key = "NativeActions"; Label = "Extra PC keys" },
        [pscustomobject]@{ Key = "AircraftBumperYaw"; Label = "Aircraft roll and fire keys (1 = on)" },
        [pscustomobject]@{ Key = "AircraftTenkeyless"; Label = "Aircraft look keys for tenkeyless boards (1 = on)" },
        [pscustomobject]@{ Key = "WalkScale"; Label = "Slow walk speed (0.1-1.0 or 10%-100%)" },
        [pscustomobject]@{ Key = "AutoPadLayout"; Label = "Match controller layout" },
        [pscustomobject]@{ Key = "KeyboardDriving"; Label = "Keyboard vehicle controls" },
        [pscustomobject]@{ Key = "VehicleAutoCenter"; Label = "Vehicle camera auto-center" },
        [pscustomobject]@{ Key = "SprintMode"; Label = "Sprint input" }
    )
    foreach ($sc in $scalarRows) {
        $scKey = [string]$sc.Key
        $row = New-Object System.Windows.Controls.Grid
        $row.Margin = New-Object System.Windows.Thickness(0, 2, 0, 4)
        $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = New-Object System.Windows.GridLength(220)
        $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
        [void]$row.ColumnDefinitions.Add($c1); [void]$row.ColumnDefinitions.Add($c2)
        $lb = New-Object System.Windows.Controls.TextBlock; $lb.Text = [string]$sc.Label; $lb.Foreground = Get-UiBrush $App "Teal"; $lb.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
        $tb = New-Object System.Windows.Controls.TextBox; $tb.Text = [string]$vals[$scKey]; $tb.Height = 36; $tb.MinHeight = 36
        [System.Windows.Controls.Grid]::SetColumn($tb, 1)
        [void]$row.Children.Add($lb); [void]$row.Children.Add($tb)
        [void]$sp.Children.Add($row)
        $boxes[$scKey] = $tb
    }

    # Action bindings with live Record button
    foreach ($act in @(Get-VodkaBindingActions)) {
        $row = New-Object System.Windows.Controls.Grid
        $row.Margin = New-Object System.Windows.Thickness(0, 2, 0, 4)
        $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = New-Object System.Windows.GridLength(220)
        $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
        $c3 = New-Object System.Windows.Controls.ColumnDefinition; $c3.Width = [System.Windows.GridLength]::Auto
        [void]$row.ColumnDefinitions.Add($c1); [void]$row.ColumnDefinitions.Add($c2); [void]$row.ColumnDefinitions.Add($c3)
        $lb = New-Object System.Windows.Controls.TextBlock; $lb.Text = "$($act.Label) ($($act.Key))"; $lb.Foreground = Get-UiBrush $App "Text"; $lb.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
        $tb = New-Object System.Windows.Controls.TextBox; $tb.Text = [string]$vals[$act.Key]; $tb.Height = 36; $tb.MinHeight = 36; $tb.Tag = "Press Record or type key..."
        $rb = New-Object System.Windows.Controls.Button; $rb.Content = "Record"; $rb.Height = 36; $rb.MinHeight = 36; $rb.Padding = New-Object System.Windows.Thickness(10, 0, 10, 0); $rb.Margin = New-Object System.Windows.Thickness(6, 0, 0, 0)
        $rb.Tag = @{ Box = $tb; Label = $act.Label; Win = $win }
        $rb.add_Click({
            param($s, $ev)
            $t = $s.Tag
            $tok = Show-VodkaKeyRecorderModal $t.Win $t.Label
            if ($tok -ne "") { $t.Box.Text = $tok }
        })
        [System.Windows.Controls.Grid]::SetColumn($tb, 1)
        [System.Windows.Controls.Grid]::SetColumn($rb, 2)
        [void]$row.Children.Add($lb); [void]$row.Children.Add($tb); [void]$row.Children.Add($rb)
        [void]$sp.Children.Add($row)
        $boxes[$act.Key] = $tb
    }

    $scroll.Content = $sp
    [void]$dock.Children.Add($scroll)
    $win.Content = $dock

    $bReset.Tag = $boxes
    $bReset.add_Click({
        param($s, $ev)
        $defs = Get-DefaultVodkaBindings
        foreach ($k in @($s.Tag.Keys)) { if ($defs.Contains($k)) { $s.Tag[$k].Text = [string]$defs[$k] } }
    })
    $bSave.Tag = @{ Boxes = $boxes; Path = $path; Vals = $vals; Win = $win }
    $bSave.add_Click({
        param($s, $ev)
        $t = $s.Tag
        foreach ($k in @($t.Boxes.Keys)) { $t.Vals[$k] = ([string]$t.Boxes[$k].Text).Trim() }
        [void](Write-VodkaBindingsIni $t.Path $t.Vals)
        $t.Win.Close()
    })
    $bClose.add_Click({ param($s, $ev) $win.Close() })
    [void]$win.ShowDialog()
        Set-Status $App "Keybindings saved." "ok"
}

function Invoke-UiOpenBindingsEditor($App, $Control, $Info) {
    Show-BindingsEditorDialog $App
}
