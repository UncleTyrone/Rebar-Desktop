# lib/ShellUx.ps1: UI handlers for Milestone 1 launcher shell UX: collapsible icon-rail sidebar,
# theme switcher, 19-language + RTL localizer, UI scale slider, Start Maximized, Release Notes
# timeline + Outdated banner, and 3-step First-Run Welcome Wizard. Pure PS 5.1, ASCII only.

function Set-UiSidebarCollapsed($App, [bool]$Collapsed) {
    $e = $App.El
    if (-not $e.ContainsKey("SidebarCol")) { return }
    # Collapsed rail stays wide enough for the whole word Expand. 64px left about 28px for the
    # label after the rail margin and the button padding, so the word clipped to "Expa".
    $e.SidebarCol.Width = New-Object System.Windows.GridLength ($(if ($Collapsed) { 84 } else { 224 }))
    if ($e.ContainsKey("SidebarDock")) {
        $dock = if ($Collapsed) { 6 } else { 10 }
        $e.SidebarDock.Margin = New-Object System.Windows.Thickness $dock
    }
    if ($e.ContainsKey("SidebarScroll")) {
        # A visible scrollbar shifts the icon column off the rail center.
        $e.SidebarScroll.VerticalScrollBarVisibility = if ($Collapsed) { "Hidden" } else { "Auto" }
    }
    if ($e.ContainsKey("SidebarToggle")) {
        $e.SidebarToggle.Content = if ($Collapsed) { "Expand" } else { "Collapse menu" }
        $pad = if ($Collapsed) { 4 } else { 8 }
        $e.SidebarToggle.Padding = New-Object System.Windows.Thickness $pad, 0, $pad, 0
        $e.SidebarToggle.ToolTip = if ($Collapsed) { "Expand navigation rail" } else { "Collapse navigation rail to icons" }
    }
    if (-not $App.ContainsKey("NavLabels") -or $null -eq $App["NavLabels"]) { $App["NavLabels"] = @{} }
    foreach ($navName in @((Get-PageNames).Values)) {
        if (-not $e.ContainsKey($navName)) { continue }
        $rb = $e[$navName]
        if (-not $App.NavLabels.ContainsKey($navName) -and [string]$rb.Content -ne "") {
            $App.NavLabels[$navName] = [string]$rb.Content
        }
        $orig = [string]$App.NavLabels[$navName]
        if ($Collapsed) {
            $rb.Content = ""
            $rb.ToolTip = $orig
            $rb.HorizontalContentAlignment = "Center"
            $rb.Padding = New-Object System.Windows.Thickness(0, 9, 0, 9)
        } else {
            $rb.Content = $orig
            $rb.ToolTip = $null
            $rb.HorizontalContentAlignment = "Left"
            $rb.Padding = New-Object System.Windows.Thickness(12, 9, 12, 9)
        }
    }
}

function Invoke-UiSidebarToggle($App, $Control, $Info) {
    $App.Settings.SidebarCollapsed = -not [bool]$App.Settings.SidebarCollapsed
    Set-UiSidebarCollapsed $App ([bool]$App.Settings.SidebarCollapsed)
    Save-AppSettings $App
}

function Sync-UiShellPreferences($App) {
    $e = $App.El
    $s = $App.Settings
    $App.Loading = $true
    try {
        if ($e.ContainsKey("ThemePicker")) {
            $modes = @(Get-RebarThemeModes)
            $curTheme = [string]$s.Theme
            if ($e.ThemePicker.Items.Count -eq 0) {
                $e.ThemePicker.DisplayMemberPath = ""
                $e.ThemePicker.SelectedValuePath = ""
                foreach ($m in $modes) {
                    $cbi = New-Object System.Windows.Controls.ComboBoxItem
                    $cbi.Content = [string]$m.Label
                    $cbi.Tag = [string]$m.Id
                    [void]$e.ThemePicker.Items.Add($cbi)
                }
            }
            $pick = $null
            foreach ($it in @($e.ThemePicker.Items)) { if ([string]$it.Tag -ieq $curTheme) { $pick = $it; break } }
            if ($null -ne $pick) { $e.ThemePicker.SelectedItem = $pick } elseif ($e.ThemePicker.Items.Count -gt 0) { $e.ThemePicker.SelectedIndex = 0 }
        }
        if ($e.ContainsKey("LanguagePicker")) {
            $langs = @(Get-SupportedLanguages)
            $curLang = Resolve-LanguageCode ([string]$s.Language)
            if ($e.LanguagePicker.Items.Count -eq 0) {
                $e.LanguagePicker.DisplayMemberPath = ""
                $e.LanguagePicker.SelectedValuePath = ""
                foreach ($l in $langs) {
                    $cbi = New-Object System.Windows.Controls.ComboBoxItem
                    $cbi.Content = [string]$l.Name
                    $cbi.Tag = [string]$l.Code
                    [void]$e.LanguagePicker.Items.Add($cbi)
                }
            }
            $pickL = $null
            foreach ($it in @($e.LanguagePicker.Items)) { if ([string]$it.Tag -ieq $curLang) { $pickL = $it; break } }
            if ($null -ne $pickL) { $e.LanguagePicker.SelectedItem = $pickL } elseif ($e.LanguagePicker.Items.Count -gt 0) { $e.LanguagePicker.SelectedIndex = 0 }
        }
        if ($e.ContainsKey("UiScaleSlider")) {
            $sc = [Math]::Max(50, [Math]::Min(100, [int]$s.UiScale))
            $e.UiScaleSlider.Value = $sc
            if ($e.ContainsKey("UiScaleText")) { $e.UiScaleText.Text = "$sc%" }
        }
        if ($e.ContainsKey("StartMaximizedCheck")) {
            $e.StartMaximizedCheck.IsChecked = [bool]$s.StartMaximized
        }
        if ($e.ContainsKey("RememberWindowStateCheck")) {
            $e.RememberWindowStateCheck.IsChecked = [bool](-not $s.Contains("RememberWindowState") -or $s.RememberWindowState)
        }
        if ($e.ContainsKey("AutoRuntimesCheck")) {
            $e.AutoRuntimesCheck.IsChecked = [bool](-not $s.Contains("AutoRuntimes") -or $s.AutoRuntimes)
        }
        if ($e.ContainsKey("PortableModeStatus")) {
            if (Test-RebarPortableMode ([string]$App.Settings.Exe) ([string]$App.AppRoot)) {
                $e.PortableModeStatus.Text = "Portable mode"
                $e.PortableModeStatus.ToolTip = Get-RebarHomeDir
                $e.PortableModeStatus.Foreground = Get-UiBrush $App "Teal"
            } else {
                $e.PortableModeStatus.Text = "Standard mode"
                $e.PortableModeStatus.ToolTip = "Data stays in AppData"
                $e.PortableModeStatus.Foreground = Get-UiBrush $App "Muted"
            }
        }
    } finally { $App.Loading = $false }
}

function Apply-UiShellPreferences($App) {
    $s = $App.Settings
    $resolvedTheme = Resolve-RebarTheme ([string]$s.Theme)
    # Default Vice-Sunset Dark is already active from Theme.xaml; only swap brushes when light or explicitly changed.
    if ($resolvedTheme -ne "dark") {
        try { [void](Apply-RebarTheme $App.Root $App.Window ([string]$s.Theme)) } catch { }
    } elseif ($null -ne $App.Window -and -not [bool]$App.Headless) {
        try {
            $App.Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::ApplicationIdle, [Action]{
                $a = Get-RebarApp
                if ($null -ne $a -and $null -ne $a.Window) { Set-WindowImmersiveDarkMode $a.Window $true }
            }) | Out-Null
        } catch { }
    }
    if ([int]$s.UiScale -ne 100) {
        try { [void](Apply-RebarUiScale $App.Root ([int]$s.UiScale)) } catch { }
    }
    if ([bool]$s.SidebarCollapsed) {
        try { Set-UiSidebarCollapsed $App $true } catch { }
    }
    if ([string]$s.Language -ne "" -and [string]$s.Language -ne "en") {
        try { [void](Apply-RebarLocalization $App.Window $App.Root ([string]$App.AppRoot) ([string]$s.Language)) } catch { }
    }
    if ([bool]$s.StartMaximized -and $null -ne $App.Window -and -not [bool]$App.Headless) {
        try { $App.Window.WindowState = [System.Windows.WindowState]::Maximized } catch { }
    }
    Sync-UiShellPreferences $App
}

function Invoke-UiThemeChanged($App, $Control, $Info) {
    if ($App.Loading) { return }
    $sel = $App.El.ThemePicker.SelectedItem
    $val = if ($null -ne $sel -and $null -ne $sel.Tag) { [string]$sel.Tag } else { "" }
    if ($val -eq "") { return }
    $App.Settings.Theme = $val
    $resolved = Apply-RebarTheme $App.Root $App.Window $val
    Save-AppSettings $App
    Set-Status $App "Theme switched to $([string]$sel.Content)." "ok"
}

function Invoke-UiLanguageChanged($App, $Control, $Info) {
    if ($App.Loading) { return }
    $sel = $App.El.LanguagePicker.SelectedItem
    $val = if ($null -ne $sel -and $null -ne $sel.Tag) { [string]$sel.Tag } else { "" }
    if ($val -eq "") { return }
    $resolved = Resolve-LanguageCode $val
    $App.Settings.Language = $resolved
    [void](Apply-RebarLocalization $App.Window $App.Root ([string]$App.AppRoot) $resolved)
    Save-AppSettings $App
    Set-Status $App "Language set to $([string]$sel.Content)." "ok"
}

function Invoke-UiScaleChanged($App, $Control, $Info) {
    if ($App.Loading) { return }
    $sc = [int][Math]::Round([double]$App.El.UiScaleSlider.Value)
    $clamped = Apply-RebarUiScale $App.Root $sc
    $App.Settings.UiScale = $clamped
    if ($App.El.ContainsKey("UiScaleText")) { $App.El.UiScaleText.Text = "$clamped%" }
    Save-AppSettings $App
}

function Invoke-UiStartMaximizedChanged($App, $Control, $Info) {
    if ($App.Loading) { return }
    $App.Settings.StartMaximized = [bool]$App.El.StartMaximizedCheck.IsChecked
    Save-AppSettings $App
}

function Invoke-UiRememberWindowStateChanged($App, $Control, $Info) {
    if ($App.Loading) { return }
    $App.Settings.RememberWindowState = [bool]$App.El.RememberWindowStateCheck.IsChecked
    Save-AppSettings $App
}

function Invoke-UiAutoRuntimesChanged($App, $Control, $Info) {
    if ($App.Loading) { return }
    $App.Settings.AutoRuntimes = [bool]$App.El.AutoRuntimesCheck.IsChecked
    Save-AppSettings $App
}

function Update-UiOutdatedBanner($App) {
    $e = $App.El
    if (-not $e.ContainsKey("OutdatedBanner")) { return }
    $info = $App.UpdateInfo
    if ($null -eq $info -or -not [bool]$info.UpdateAvailable) {
        $e.OutdatedBanner.Visibility = "Collapsed"
        return
    }
    $cur = [string]$info.CurrentVersion
    $lat = [string]$info.LatestVersion
    $e.OutdatedBannerText.Text = "Rebar $lat is available. You have $cur."
    $e.OutdatedBanner.Visibility = "Visible"
}

function Update-ReleaseNotesPage($App, [string]$FilterKind = "") {
    $e = $App.El
    if (-not $e.ContainsKey("RelTimeline")) { return }
    $App.RelNotesFill = $null
    if ($FilterKind -ne "") { $App["RelFilterKind"] = $FilterKind }
    $kind = if ($App.ContainsKey("RelFilterKind") -and [string]$App["RelFilterKind"] -ne "") { [string]$App["RelFilterKind"] } else { "All" }
    $bundled = @(Get-BundledReleaseNotes ([string]$App.AppRoot))
    $remote = if ($App.ContainsKey("RemoteReleases") -and $null -ne $App["RemoteReleases"]) { @($App["RemoteReleases"]) } else { @() }
    $notes = @(Merge-ReleaseNotes $bundled $remote (Get-RebarVersion))
    $panel = $e.RelTimeline
    $panel.Children.Clear()
    if ($notes.Count -eq 0) {
        $tb = New-Object System.Windows.Controls.TextBlock
        $tb.Text = if ([bool]$App.ReleaseNotesLoading) { "Loading release notes..." } else { "No release notes loaded yet. Click Refresh to check for updates." }
        $tb.Foreground = Get-UiBrush $App "Dim"
        [void]$panel.Children.Add($tb)
        return
    }
    foreach ($note in $notes) {
        [void](Add-ReleaseNotesCard $App $note $kind)
    }
}

function Add-ReleaseNotesCard($App, $Note, [string]$Kind) {
    $e = $App.El
    if (-not $e.ContainsKey("RelTimeline") -or $null -eq $Note) { return $false }
    $items = @(Get-FilteredReleaseItems $Note $Kind)
    if ($Kind -ne "All" -and $items.Count -eq 0) { return $false }
    $panel = $e.RelTimeline
        $note = $Note
        $card = New-Object System.Windows.Controls.Border
        $card.Background = Get-UiBrush $App "Surface"
        $card.BorderBrush = Get-UiBrush $App "Line"
        $card.BorderThickness = New-Object System.Windows.Thickness(1)
        $card.CornerRadius = New-Object System.Windows.CornerRadius(10)
        $card.Padding = New-Object System.Windows.Thickness(16, 14, 16, 14)
        $card.Margin = New-Object System.Windows.Thickness(0, 0, 0, 12)
        $sp = New-Object System.Windows.Controls.StackPanel

        $hdr = New-Object System.Windows.Controls.StackPanel
        $hdr.Orientation = [System.Windows.Controls.Orientation]::Horizontal
        $vtb = New-Object System.Windows.Controls.TextBlock
        $vtb.Text = "Rebar $($note.Version)"
        $vtb.FontSize = 16
        $vtb.FontWeight = [System.Windows.FontWeights]::SemiBold
        $vtb.Foreground = Get-UiBrush $App "Text"
        [void]$hdr.Children.Add($vtb)
        if ([string]$note.PublishedAt -ne "") {
            $dtb = New-Object System.Windows.Controls.TextBlock
            $dtb.Text = "  ($($note.PublishedAt))"
            $dtb.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
            $dtb.Foreground = Get-UiBrush $App "Dim"
            [void]$hdr.Children.Add($dtb)
        }
        if ([bool]$note.IsAvailable) {
            $badge = New-Object System.Windows.Controls.Border
            $badge.Background = Get-UiBrush $App "OkSoft"
            $badge.BorderBrush = Get-UiBrush $App "Ok"
            $badge.BorderThickness = New-Object System.Windows.Thickness(1)
            $badge.CornerRadius = New-Object System.Windows.CornerRadius(6)
            $badge.Padding = New-Object System.Windows.Thickness(6, 2, 6, 2)
            $badge.Margin = New-Object System.Windows.Thickness(10, 0, 0, 0)
            $bt = New-Object System.Windows.Controls.TextBlock
            $bt.Text = "UPDATE AVAILABLE"
            $bt.FontSize = 10
            $bt.FontWeight = [System.Windows.FontWeights]::Bold
            $bt.Foreground = Get-UiBrush $App "Ok"
            $badge.Child = $bt
            [void]$hdr.Children.Add($badge)
        }
        [void]$sp.Children.Add($hdr)

        if ([string]$note.Summary -ne "") {
            $sum = New-Object System.Windows.Controls.TextBlock
            $sum.Text = [string]$note.Summary
            $sum.Foreground = Get-UiBrush $App "Muted"
            $sum.TextWrapping = [System.Windows.TextWrapping]::Wrap
            $sum.Margin = New-Object System.Windows.Thickness(0, 6, 0, 8)
            [void]$sp.Children.Add($sum)
        }

        $lastKind = ""
        foreach ($it in $items) {
            $kindName = [string]$it.Kind
            if ($Kind -eq "All" -and $kindName -ne $lastKind) {
                $group = New-Object System.Windows.Controls.TextBlock
                $group.Text = $kindName
                $group.FontSize = 12
                $group.FontWeight = [System.Windows.FontWeights]::SemiBold
                $group.Margin = New-Object System.Windows.Thickness(0, 10, 0, 2)
                $groupBrush = switch ($kindName) {
                    "New"      { "Ok" }
                    "Security" { "Bad" }
                    "Fixed"    { "Teal" }
                    "Improved" { "Gold" }
                    default    { "Muted" }
                }
                $group.Foreground = Get-UiBrush $App $groupBrush
                [void]$sp.Children.Add($group)
                $lastKind = $kindName
            }
            $row = New-Object System.Windows.Controls.Grid
            $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = [System.Windows.GridLength]::Auto
            $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = New-Object System.Windows.GridLength 1, ([System.Windows.GridUnitType]::Star)
            [void]$row.ColumnDefinitions.Add($c0); [void]$row.ColumnDefinitions.Add($c1)
            $row.Margin = New-Object System.Windows.Thickness(0, 4, 0, 4)
            $kBrush = switch ($kindName) {
                "New"      { "Ok" }
                "Security" { "Bad" }
                "Fixed"    { "Teal" }
                "Improved" { "Gold" }
                default    { "Muted" }
            }
            $kt = New-Object System.Windows.Controls.TextBlock
            $kt.Text = "[$kindName]"
            $kt.FontWeight = [System.Windows.FontWeights]::SemiBold
            $kt.Foreground = Get-UiBrush $App $kBrush
            $kt.MinWidth = 78
            $kt.Margin = New-Object System.Windows.Thickness(0, 0, 8, 0)
            [System.Windows.Controls.Grid]::SetColumn($kt, 0)
            $tt = New-Object System.Windows.Controls.TextBlock
            $tt.Text = [string]$it.Text
            $tt.TextWrapping = [System.Windows.TextWrapping]::Wrap
            $tt.Foreground = Get-UiBrush $App "Text"
            [System.Windows.Controls.Grid]::SetColumn($tt, 1)
            [void]$row.Children.Add($kt)
            [void]$row.Children.Add($tt)
            [void]$sp.Children.Add($row)
        }
        $card.Child = $sp
        [void]$panel.Children.Add($card)
    return $true
}

function Start-ReleaseNotesPageFill($App) {
    # Clears the timeline and remembers the notes so the page can add one card at a time.
    $e = $App.El
    if (-not $e.ContainsKey("RelTimeline")) { $App.RelNotesFill = $null; return }
    $kind = if ($App.ContainsKey("RelFilterKind") -and [string]$App["RelFilterKind"] -ne "") { [string]$App["RelFilterKind"] } else { "All" }
    $bundled = @(Get-BundledReleaseNotes ([string]$App.AppRoot))
    $remote = if ($App.ContainsKey("RemoteReleases") -and $null -ne $App["RemoteReleases"]) { @($App["RemoteReleases"]) } else { @() }
    $notes = @(Merge-ReleaseNotes $bundled $remote (Get-RebarVersion))
    $e.RelTimeline.Children.Clear()
    if ($notes.Count -eq 0) {
        $tb = New-Object System.Windows.Controls.TextBlock
        $tb.Text = if ([bool]$App.ReleaseNotesLoading) { "Loading release notes..." } else { "No release notes loaded yet. Click Refresh to check for updates." }
        $tb.Foreground = Get-UiBrush $App "Dim"
        [void]$e.RelTimeline.Children.Add($tb)
        $App.RelNotesFill = $null
        return
    }
    $App.RelNotesFill = @{ Notes = $notes; Index = 0; Kind = $kind }
}

function Add-ReleaseNotesPageSlice($App) {
    # Adds the next release card. Returns $true while more cards remain.
    $fill = $App.RelNotesFill
    if ($null -eq $fill) { return $false }
    $notes = @($fill.Notes)
    $i = [int]$fill.Index
    while ($i -lt $notes.Count) {
        $added = [bool](Add-ReleaseNotesCard $App $notes[$i] ([string]$fill.Kind))
        $i++
        $fill.Index = $i
        if ($added) { break }
    }
    if ($i -ge $notes.Count) { $App.RelNotesFill = $null; return $false }
    return $true
}

function Invoke-UiRelFilter($App, $Control, $Info) {
    $kind = if ($null -ne $Control -and [string]$Control.Tag -ne "") { [string]$Control.Tag } else { "All" }
    Update-ReleaseNotesPage $App $kind
}

function Start-UiReleaseNotesLoad($App, [switch]$Force) {
    if ([bool]$App.ReleaseNotesLoading) { return }
    if (-not $Force -and $null -ne $App.RemoteReleases) { return }
    $App.ReleaseNotesLoading = $true
    if ($App.El.ContainsKey("RelRefresh")) { $App.El.RelRefresh.IsEnabled = $false }
    if ([bool]$App.Headless) {
        $App.ReleaseNotesLoading = $false
        if ($App.El.ContainsKey("RelRefresh")) { $App.El.RelRefresh.IsEnabled = $true }
        return
    }
    Set-Status $App "Loading latest release notes..." "info"
    $script = @'
param()
$rels = @(Get-RebarGitHubReleases)
[pscustomobject]@{ Releases = @($rels) }
'@
    [void](Start-UiJob $App "release-notes" $script @() "Complete-UiReleaseNotesLoad")
}

function Complete-UiReleaseNotesLoad($App, $Result, [string]$ErrorText) {
    $App.ReleaseNotesLoading = $false
    if ($App.El.ContainsKey("RelRefresh")) { $App.El.RelRefresh.IsEnabled = $true }
    if ($ErrorText -ne "") {
        Update-ReleaseNotesPage $App
        Set-Status $App "Showing local release notes." "info"
        return
    }
    $App.RemoteReleases = if ($null -ne $Result -and $null -ne $Result.PSObject.Properties["Releases"]) { @($Result.Releases) } elseif ($null -ne $Result) { @($Result) } else { @() }
    Update-ReleaseNotesPage $App
    Set-Status $App "Loaded $($App.RemoteReleases.Count) release(s)." "ok"
}

function Invoke-UiRelRefresh($App, $Control, $Info) {
    Start-UiReleaseNotesLoad $App -Force
}

function Show-RebarWelcomeWizard($App) {
    $body = @(
        "Step 1 - Appearance & Language: Choose Dark, Light, or System theme and your preferred language under Settings.",
        "",
        "Step 2 - Game & Runtimes: Select your game folder on Play or Settings, then check PC Setup for automatic crash fixes and runtimes.",
        "",
        "Step 3 - Ready to Play: Your saves back up automatically before each launch. Browse mods, keybindings, saves, and photos from the sidebar."
    ) -join "`r`n"
    $ans = Show-RebarDialog -Owner $App.Window -Title "Welcome to Rebar" -Kind "info" `
        -Message "Quick 3-step setup guide to get started." `
        -Details $body `
        -Buttons @("Go to PC Setup", "Start on Play")
    $App.Settings.WelcomeSetupDone = $true
    Save-AppSettings $App
    if ($ans -eq "Go to PC Setup") { Show-Page $App "Setup" }
}

function Invoke-UiOpenWelcomeWizard($App, $Control, $Info) {
    Show-RebarWelcomeWizard $App
}
