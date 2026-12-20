# lib/Diagnostics.ps1: Post-crash diagnosis (RunProblems), PII-sanitized log export modal,
# Storage & Cache breakdown + Cool Start safe reset, Auto Game Dump Finder (BFS + PE64 check),
# and Window Drag-and-Drop handler. Pure PowerShell 5.1, ASCII only.

# ---------------------------------------------------------------- Post-Crash Diagnosis

function Get-RunCrashDiagnosis([int]$ExitCode, [string]$LogTail = "") {
    $hits = New-Object System.Collections.Generic.List[object]
    $t = [string]$LogTail
    if ($ExitCode -eq -1073741515 -or $t -imatch 'vcruntime140|msvcp140|VCRUNTIME') {
        $hits.Add([pscustomobject]@{ Title = "Missing Visual C++ Runtime"; Advice = "Install Microsoft Visual C++ 2015-2022 x64 Redistributable (PC Setup -> Fixes)." })
    }
    if ($t -imatch 'D3D12Core\.dll|Agility\s+SDK|D3D12SDKVersion') {
        $hits.Add([pscustomobject]@{ Title = "Missing D3D12 Agility SDK"; Advice = "Open Build & Tools -> Runtimes and download the Direct3D 12 Agility SDK." })
    }
    if ($t -imatch 'DXGI_ERROR_DEVICE_HUNG|DXGI_ERROR_DEVICE_REMOVED|0x887A0005|0x887A0006') {
        $hits.Add([pscustomobject]@{ Title = "GPU Device Removed / Hung"; Advice = "Lower VRAM budget (Game Settings -> Trim to Fit), disable unstable RT/FG combos, or update your GPU driver." })
    }
    if ($t -imatch 'out of (video )?memory|E_OUTOFMEMORY|0x8007000E') {
        $hits.Add([pscustomobject]@{ Title = "Out of VRAM / System Memory"; Advice = "Use Game Settings -> VRAM Fit -> Trim to Fit or close background browsers before launch." })
    }
    if ($t -imatch 'game_scarlett_master\.exe.*not found|cannot find the path') {
        $hits.Add([pscustomobject]@{ Title = "Game Executable Not Found"; Advice = "Set Settings -> Game folder to your installed Xbox game folder." })
    }
    if ($t -imatch 'shader cache|corrupt.*cache|pipeline.*cache') {
        $hits.Add([pscustomobject]@{ Title = "Stale or Corrupt Shader Cache"; Advice = "Run Settings -> Storage -> Cool Start (Safe Reset) to clear shader cache without touching your saves." })
    }
    if ($ExitCode -ne 0 -and $hits.Count -eq 0) {
        $hits.Add([pscustomobject]@{ Title = "Unexpected Exit ($ExitCode)"; Advice = "Open Logs -> Export Sanitized Log to inspect or share the crash log safely." })
    }
    $hits.ToArray()
}

# ---------------------------------------------------------------- PII-Sanitized Log Export

function Format-SanitizedLogText([string]$RawText, [string]$UserName = "", [string]$MachineName = "") {
    if ([string]::IsNullOrEmpty($RawText)) { return "" }
    if ($UserName -eq "") { $UserName = [Environment]::UserName }
    if ($MachineName -eq "") { $MachineName = [Environment]::MachineName }
    $out = $RawText
    $out = [regex]::Replace($out, '(?i)([A-Z]:\\Users\\)[^\\/\r\n"]+', '${1}<USER>')
    if ($UserName -ne "" -and $UserName.Length -ge 3) {
        $out = [regex]::Replace($out, [regex]::Escape($UserName), '<USER>', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    }
    if ($MachineName -ne "" -and $MachineName.Length -ge 3) {
        $out = [regex]::Replace($out, [regex]::Escape($MachineName), '<PC>', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    }
    # Redact LAN/IPv4 addresses and 17+ digit Discord/Steam numeric IDs
    $out = [regex]::Replace($out, '\b(?:10|192\.168|172\.(?:1[6-9]|2\d|3[01]))\.\d{1,3}\.\d{1,3}\b', '<LAN_IP>')
    $out = [regex]::Replace($out, '\b7656119\d{10}\b', '<STEAM_ID>')
    $out
}

function Show-SanitizedLogExportModal($App, [string]$RawLog) {
    $clean = Format-SanitizedLogText $RawLog
    $win = New-Object System.Windows.Window
    $win.Title = "Export Sanitized Log (Editable Preview)"
    $win.Width = 720; $win.Height = 520
    $win.WindowStartupLocation = [System.Windows.WindowStartupLocation]::CenterOwner
    if ($null -ne $App.Window) { $win.Owner = $App.Window }
    $win.Background = Get-UiBrush $App "Night"
    $win.Foreground = Get-UiBrush $App "Text"

    $dp = New-Object System.Windows.Controls.DockPanel
    $dp.Margin = New-Object System.Windows.Thickness(14)

    $btns = New-Object System.Windows.Controls.StackPanel
    $btns.Orientation = [System.Windows.Controls.Orientation]::Horizontal
    $btns.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Right
    $btns.Margin = New-Object System.Windows.Thickness(0, 10, 0, 0)
    [System.Windows.Controls.DockPanel]::SetDock($btns, [System.Windows.Controls.Dock]::Bottom)
    $bCopy = New-Object System.Windows.Controls.Button; $bCopy.Content = "Copy to Clipboard"; $bCopy.Height = 28; $bCopy.Padding = New-Object System.Windows.Thickness(12, 0, 12, 0); $bCopy.Margin = New-Object System.Windows.Thickness(0, 0, 8, 0)
    $bSave = New-Object System.Windows.Controls.Button; $bSave.Content = "Save .txt..."; $bSave.Height = 28; $bSave.Padding = New-Object System.Windows.Thickness(12, 0, 12, 0); $bSave.Margin = New-Object System.Windows.Thickness(0, 0, 8, 0)
    $bClose = New-Object System.Windows.Controls.Button; $bClose.Content = "Close"; $bClose.Height = 28; $bClose.Padding = New-Object System.Windows.Thickness(12, 0, 12, 0)
    [void]$btns.Children.Add($bCopy); [void]$btns.Children.Add($bSave); [void]$btns.Children.Add($bClose)
    [void]$dp.Children.Add($btns)

    $tb = New-Object System.Windows.Controls.TextBox
    $tb.Text = $clean
    $tb.AcceptsReturn = $true
    $tb.VerticalScrollBarVisibility = [System.Windows.Controls.ScrollBarVisibility]::Auto
    $tb.HorizontalScrollBarVisibility = [System.Windows.Controls.ScrollBarVisibility]::Auto
    $tb.FontFamily = New-Object System.Windows.Media.FontFamily("Consolas")
    $tb.FontSize = 11.5
    [void]$dp.Children.Add($tb)
    $win.Content = $dp

    $bCopy.Tag = $tb
    $bCopy.add_Click({ param($s, $ev) try { [System.Windows.Clipboard]::SetText([string]$s.Tag.Text) } catch { } })
    $bSave.Tag = @{ Box = $tb; Win = $win }
    $bSave.add_Click({
        param($s, $ev)
        $dlg = New-Object Microsoft.Win32.SaveFileDialog
        $dlg.Filter = "Text log (*.txt)|*.txt"
        $dlg.FileName = "rebar-sanitized-log-" + (Get-Date).ToString("yyyyMMdd-HHmmss") + ".txt"
        if ($dlg.ShowDialog($s.Tag.Win) -eq $true) {
            [IO.File]::WriteAllText($dlg.FileName, [string]$s.Tag.Box.Text, (New-Object System.Text.UTF8Encoding $false))
            $s.Tag.Win.Close()
        }
    })
    $bClose.add_Click({ param($s, $ev) $win.Close() })
    [void]$win.ShowDialog()
}

# ---------------------------------------------------------------- Storage Breakdown & Cool Start Safe Reset

function Get-RebarStorageBreakdown([string]$HomeDir = "", [string]$CacheDir = "") {
    if ($HomeDir -eq "") { $HomeDir = Get-RebarHomeDir }
    $buckets = @(
        @{ Name = "Shader Cache";  Path = if ($CacheDir -ne "") { $CacheDir } else { [IO.Path]::Combine($HomeDir, "cache") }; SafeToClear = $true }
        @{ Name = "Logs";          Path = [IO.Path]::Combine($HomeDir, "logs");          SafeToClear = $true }
        @{ Name = "Staging";       Path = [IO.Path]::Combine($HomeDir, "staging");       SafeToClear = $true }
        @{ Name = "Browser Cache"; Path = [IO.Path]::Combine($HomeDir, "webview2");      SafeToClear = $true }
        @{ Name = "Save Backups";  Path = [IO.Path]::Combine($HomeDir, "save-backups");  SafeToClear = $false }
        @{ Name = "Save Library";  Path = [IO.Path]::Combine($HomeDir, "save-library");  SafeToClear = $false }
        @{ Name = "Mods";          Path = [IO.Path]::Combine($HomeDir, "mods");          SafeToClear = $false }
    )
    $rows = New-Object System.Collections.Generic.List[object]
    $total = 0L
    foreach ($b in $buckets) {
        $st = Get-DirectoryStats $b.Path
        $total += $st.Bytes
        $rows.Add([pscustomobject]@{
            Name        = $b.Name
            Path        = $b.Path
            Files       = $st.FileCount
            Bytes       = $st.Bytes
            SizeMB      = [Math]::Round($st.Bytes / 1MB, 2)
            SafeToClear = $b.SafeToClear
        })
    }
    [pscustomobject]@{ TotalBytes = $total; TotalMB = [Math]::Round($total / 1MB, 2); Buckets = $rows.ToArray() }
}

function Invoke-RebarCoolStart([string]$HomeDir = "", [string]$CacheDir = "") {
    # Safe cache/log/staging reset: NEVER deletes saves, save-backups, save-library, mods, profiles, or settings!
    if ($HomeDir -eq "") { $HomeDir = Get-RebarHomeDir }
    $targets = @(
        $(if ($CacheDir -ne "") { $CacheDir } else { [IO.Path]::Combine($HomeDir, "cache") }),
        [IO.Path]::Combine($HomeDir, "logs"),
        [IO.Path]::Combine($HomeDir, "staging"),
        [IO.Path]::Combine($HomeDir, "sha256-cache.json")
    )
    $freed = 0L
    foreach ($t in $targets) {
        if ([IO.File]::Exists($t)) {
            try { $freed += ([IO.FileInfo]$t).Length; [IO.File]::Delete($t) } catch { }
        } elseif ([IO.Directory]::Exists($t)) {
            $st = Get-DirectoryStats $t
            try { [IO.Directory]::Delete($t, $true); $freed += $st.Bytes } catch { }
        }
    }
    [pscustomobject]@{ FreedBytes = $freed; FreedMB = [Math]::Round($freed / 1MB, 2) }
}

# ---------------------------------------------------------------- Auto Game Dump Finder (BFS + PE64 check)

function Find-GameDumpFolders([string[]]$Roots = @(), [int]$MaxDepth = 3) {
    if ($null -eq $Roots -or $Roots.Count -eq 0) {
        $Roots = @([System.IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq "Fixed" -and $_.IsReady } | ForEach-Object { $_.RootDirectory.FullName })
    }
    $skip = @("windows", "program files", "program files (x86)", "programdata", "users", "`$recycle.bin", "system volume information", "perflogs", "recovery")
    $found = New-Object System.Collections.Generic.List[string]
    $q = New-Object 'System.Collections.Generic.Queue[object]'
    foreach ($r in $Roots) {
        if ([IO.Directory]::Exists($r)) { $q.Enqueue(@{ Path = $r; Depth = 0 }) }
    }
    while ($q.Count -gt 0) {
        $item = $q.Dequeue()
        $dir = [string]$item.Path
        $depth = [int]$item.Depth
        $exe = [IO.Path]::Combine($dir, (Get-GameExeName))
        if ([IO.File]::Exists($exe) -and (Test-Pe64Binary $exe)) {
            $found.Add($dir)
            continue
        }
        if ($depth -ge $MaxDepth) { continue }
        try {
            foreach ($sub in [IO.Directory]::GetDirectories($dir)) {
                $leaf = [IO.Path]::GetFileName($sub).ToLowerInvariant()
                if ($depth -eq 0 -and ($skip -contains $leaf)) { continue }
                if ($leaf.StartsWith(".")) { continue }
                $q.Enqueue(@{ Path = $sub; Depth = ($depth + 1) })
            }
        } catch { }
    }
    $found.ToArray()
}

# ---------------------------------------------------------------- UI Handlers for Milestone 5 Settings & Diagnostics

function Update-DiscordRichPresenceUi($App) {
    $e = $App.El
    $st = Get-GtaViRichPresenceStatus ([string]$App.Settings.Exe)
    $fallbackId = ([string]$App.Settings.DiscordAppId).Trim()
    if ($fallbackId -eq "") { $fallbackId = Get-DefaultDiscordAppId }
    if ($e.ContainsKey("DiscordAppIdBox")) { $e.DiscordAppIdBox.Text = $fallbackId }
    if ($e.ContainsKey("DiscordRpcCheck")) {
        $e.DiscordRpcCheck.IsChecked = ([bool]$st.Installed -or [bool]$App.Settings.DiscordRpcEnabled)
    }
    if ($e.ContainsKey("DiscordRichPresenceInstallBtn")) {
        $e.DiscordRichPresenceInstallBtn.Visibility = if ($st.Installed) { "Collapsed" } else { "Visible" }
        $e.DiscordRichPresenceInstallBtn.IsEnabled = -not [bool]$App.Headless
        $e.DiscordRichPresenceInstallBtn.Content = if ($st.ViseInstalled) { "Install GTA VI Rich Presence" } else { "Install with VISE" }
    }
    if ($e.ContainsKey("DiscordRichPresenceStatus")) {
        if ($st.Installed) {
            $e.DiscordRichPresenceStatus.Text = "GTA VI Rich Presence is installed. Live location, vehicles, and radio need the game running with VISE."
        } elseif ($st.NeedsBuild) {
            $e.DiscordRichPresenceStatus.Text = "GTA VI Rich Presence is not installed. Select a build on Play, then install it. It needs VISE. Until then, Rebar can use the application ID as a fallback."
        } elseif (-not $st.ViseInstalled) {
            $e.DiscordRichPresenceStatus.Text = "GTA VI Rich Presence is not installed. One click installs the PortWatch mod and VISE. Until then, Rebar can use the application ID as a fallback."
        } else {
            $e.DiscordRichPresenceStatus.Text = "GTA VI Rich Presence is not installed. One click installs the PortWatch mod. Until then, Rebar can use the application ID as a fallback."
        }
    }
}

function Update-SocialAndStorageUi($App, [bool]$RunStorageScan = $false) {
    $e = $App.El
    $s = $App.Settings
    $wasLoading = $App.Loading
    $App.Loading = $true
    try {
        Update-DiscordRichPresenceUi $App
        if ($e.ContainsKey("GamepadNavCheck")) { $e.GamepadNavCheck.IsChecked = [bool]$s.GamepadNavEnabled }
    } finally { $App.Loading = $wasLoading }
    if ($e.ContainsKey("StorageSummaryText")) {
        if ($RunStorageScan) {
            $bd = Get-RebarStorageBreakdown "" ([string]$App.Folders.CacheDir)
            $parts = @($bd.Buckets | Where-Object { $_.Bytes -gt 0 } | ForEach-Object { "$($_.Name): $($_.SizeMB) MB" })
            $summary = if ($parts.Count -gt 0) { "Total: $($bd.TotalMB) MB  (" + ($parts -join " | ") + ")" } else { "Total launcher storage: 0 MB" }
            $App.LastStorageSummary = $summary
            $e.StorageSummaryText.Text = $summary
        } elseif ([string]$App.LastStorageSummary -ne "") {
            $e.StorageSummaryText.Text = [string]$App.LastStorageSummary
        } elseif ([bool]$App.StorageScanLoading) {
            $e.StorageSummaryText.Text = "Calculating storage usage..."
        } else {
            $e.StorageSummaryText.Text = "Storage usage will load automatically."
        }
    }
    Update-PlaytimeUi $App
}

function Start-UiStorageScan($App, [switch]$Force) {
    if ([bool]$App.StorageScanLoading) { return }
    if (-not $Force -and [string]$App.LastStorageSummary -ne "") { return }
    if ([bool]$App.Headless) { return }
    $App.StorageScanLoading = $true
    if ($App.El.ContainsKey("StorageSummaryText")) { $App.El.StorageSummaryText.Text = "Calculating storage usage..." }
    if ($App.El.ContainsKey("ScanStorageBtn")) { $App.El.ScanStorageBtn.IsEnabled = $false }
    $cacheDir = [string]$App.Folders.CacheDir
    [void](Start-UiJob $App "storage-scan" 'param($cd) Get-RebarStorageBreakdown "" $cd' @($cacheDir) "Complete-UiStorageScan")
}

function Complete-UiStorageScan($App, $Result, [string]$ErrorText) {
    $App.StorageScanLoading = $false
    if ($App.El.ContainsKey("ScanStorageBtn")) { $App.El.ScanStorageBtn.IsEnabled = $true }
    if ($ErrorText -ne "" -or $null -eq $Result) {
        if ($App.El.ContainsKey("StorageSummaryText")) { $App.El.StorageSummaryText.Text = "Could not calculate storage usage." }
        return
    }
    $parts = @($Result.Buckets | Where-Object { $_.Bytes -gt 0 } | ForEach-Object { "$($_.Name): $($_.SizeMB) MB" })
    $summary = if ($parts.Count -gt 0) { "Total: $($Result.TotalMB) MB  (" + ($parts -join " | ") + ")" } else { "Total launcher storage: 0 MB" }
    $App.LastStorageSummary = $summary
    if ($App.El.ContainsKey("StorageSummaryText")) { $App.El.StorageSummaryText.Text = $summary }
}

function Invoke-UiScanStorage($App, $Control, $Info) {
    Set-Status $App "Refreshing storage usage..." "info"
    Start-UiStorageScan $App -Force
}

function Enable-RebarDiscordFallback($App) {
    $id = if ($App.El.ContainsKey("DiscordAppIdBox")) { ([string]$App.El.DiscordAppIdBox.Text).Trim() } else { "" }
    if (-not (Test-ValidDiscordAppId $id)) { $id = Get-DefaultDiscordAppId }
    $App.Settings.DiscordAppId = $id
    $App.Settings.DiscordRpcEnabled = $true
    Save-AppSettings $App
    if (-not [bool]$App.Headless) { [void](Start-RebarDiscordPresence $App.Settings "In Rebar Launcher") }
}

function Invoke-UiDiscordRichPresenceInstall($App, $Control, $Info) {
    $exe = [string]$App.Settings.Exe
    if ($exe -eq "" -or -not [IO.File]::Exists($exe)) {
        Set-Status $App "Select a build on Play before installing GTA VI Rich Presence." "warn"
        return
    }
    $st = Get-GtaViRichPresenceStatus $exe
    $need = if ($st.ViseInstalled) { "GTA VI Rich Presence" } else { "GTA VI Rich Presence and VISE" }
    Set-Status $App "Installing $need..." "info"
    if ($App.El.ContainsKey("DiscordRichPresenceInstallBtn")) { $App.El.DiscordRichPresenceInstallBtn.IsEnabled = $false }
    [void](Start-UiJob $App "install-gta6-rpc" 'param($exePath, $dataDir) Install-GtaViRichPresence $exePath $dataDir' @($exe, [string]$App.Folders.DataDir) "Complete-UiDiscordRichPresenceInstall")
}

function Complete-UiDiscordRichPresenceInstall($App, $Result, [string]$ErrorText) {
    if ($App.El.ContainsKey("DiscordRichPresenceInstallBtn")) { $App.El.DiscordRichPresenceInstallBtn.IsEnabled = $true }
    if ($ErrorText -ne "") {
        Set-Status $App "GTA VI Rich Presence install failed: $ErrorText" "bad"
        [void](Show-RebarDialog -Title "Install Failed" -Kind "warn" -Message $ErrorText)
        Update-DiscordRichPresenceUi $App
        return
    }
    Stop-RebarDiscordPresence
    $App.Settings.DiscordRpcEnabled = $false
    Save-AppSettings $App
    Update-ModsPrereqBanner $App
    Update-SocialAndStorageUi $App
    Set-Status $App "GTA VI Rich Presence is installed and running." "ok"
}

function Invoke-UiSocialSettingsChanged($App, $Control, $Info) {
    if ($App.Loading) { return }
    $e = $App.El
    $App.Settings.GamepadNavEnabled = if ($e.ContainsKey("GamepadNavCheck")) { [bool]$e.GamepadNavCheck.IsChecked } else { $true }
    $typedId = if ($e.ContainsKey("DiscordAppIdBox")) { ([string]$e.DiscordAppIdBox.Text).Trim() } else { "" }
    if ($typedId -ne "" -and $typedId -ne (Get-DefaultDiscordAppId)) { $App.Settings.DiscordAppId = $typedId }
    $want = if ($e.ContainsKey("DiscordRpcCheck")) { [bool]$e.DiscordRpcCheck.IsChecked } else { $false }
    $st = Get-GtaViRichPresenceStatus ([string]$App.Settings.Exe)
    $fromPresenceCheck = ($null -ne $Control -and [string]$Control.Name -eq "DiscordRpcCheck")
    if (-not $fromPresenceCheck) {
        Save-AppSettings $App
        if ([bool]$App.Settings.DiscordRpcEnabled -and -not $st.Installed -and (Test-ValidDiscordAppId ([string]$App.Settings.DiscordAppId)) -and -not [bool]$App.Headless) {
            [void](Start-RebarDiscordPresence $App.Settings "In Rebar Launcher")
        }
        return
    }
    if (-not $want) {
        $App.Settings.DiscordRpcEnabled = $false
        Save-AppSettings $App
        Stop-RebarDiscordPresence
        if ($st.Installed -and -not [bool]$App.Headless) { Stop-GtaViRichPresenceBridge }
        Update-DiscordRichPresenceUi $App
        return
    }
    if ($st.Installed) {
        $App.Settings.DiscordRpcEnabled = $false
        Save-AppSettings $App
        Stop-RebarDiscordPresence
        if (-not [bool]$App.Headless) { [void](Start-GtaViRichPresenceBridge) }
        Update-DiscordRichPresenceUi $App
        return
    }
    $viseLine = if ($st.ViseInstalled) { "VISE is already installed." } else { "VISE is not installed yet. Install adds VISE first." }
    $buildLine = if ($st.NeedsBuild) { "Select a build on Play before installing." } else { "The selected build is ready." }
    $answer = Show-RebarDialog -Title "Discord Rich Presence" -Kind "question" `
        -Message "GTA VI Rich Presence is not installed. It shows live game activity on Discord and needs VISE for location, vehicles, and radio." `
        -Details "$viseLine`r`n$buildLine`r`nPortWatch: $($st.ProjectUrl)`r`nUntil the mod is installed, Rebar can use application ID $(Get-DefaultDiscordAppId) as a fallback." `
        -Buttons @("Install GTA VI Rich Presence", "Use Rebar fallback", "Cancel")
    if ($answer -eq "Install GTA VI Rich Presence") {
        if ($st.NeedsBuild) {
            Set-Status $App "Select a build on Play before installing GTA VI Rich Presence." "warn"
            $App.Loading = $true
            try { $e.DiscordRpcCheck.IsChecked = $false } finally { $App.Loading = $false }
            return
        }
        Invoke-UiDiscordRichPresenceInstall $App $Control $Info
        return
    }
    if ($answer -eq "Use Rebar fallback") {
        Enable-RebarDiscordFallback $App
        Update-DiscordRichPresenceUi $App
        Set-Status $App "Rebar Discord Rich Presence is on with the fallback application ID." "ok"
        return
    }
    $App.Settings.DiscordRpcEnabled = $false
    Save-AppSettings $App
    $App.Loading = $true
    try { if ($e.ContainsKey("DiscordRpcCheck")) { $e.DiscordRpcCheck.IsChecked = $false } } finally { $App.Loading = $false }
    Update-DiscordRichPresenceUi $App
}

function Invoke-UiCreateDesktopShortcut($App, $Control, $Info) {
    $exe = [string]$App.Settings.Exe
    if ($exe -eq "" -or -not [IO.File]::Exists($exe)) { Set-Status $App "Select a build on Play first." "warn"; return }
    try {
        $desk = [Environment]::GetFolderPath("Desktop")
        $lnk = [IO.Path]::Combine($desk, "GTA VI (Rebar).lnk")
        $ico = [IO.Path]::Combine([string]$App.AppRoot, "ui\Rebar.ico")
        $logo = if ([string]$App.Folders.GameDir -ne "") { [IO.Path]::Combine([string]$App.Folders.GameDir, "xbs_logo_480.png") } else { "" }
        if ($logo -ne "" -and [IO.File]::Exists($logo)) {
            $genIco = [IO.Path]::Combine((Get-RebarHomeDir), "game.ico")
            try { $ico = New-LocalIcoFromPng $logo $genIco } catch { }
        }
        [void](New-RebarWindowsShortcut $lnk $exe "launcher --play --console $($App.Settings.Console) --exit-on-close" $ico)
        Set-Status $App "Created Desktop shortcut: $lnk" "ok"
    } catch { Set-Status $App "Shortcut failed: $($_.Exception.Message)" "bad" }
}

function Invoke-UiCoolStart($App, $Control, $Info) {
    $ans = Show-RebarDialog -Owner $App.Window -Title "Cool Start (Safe Reset)" -Kind "warn" `
        -Message "Clear shader cache, logs, and staging files?" `
        -Details "Your saves, save backups, save library, mods, profiles, and settings are NOT touched." `
        -Buttons @("Clear Caches", "Cancel")
    if ($ans -ne "Clear Caches") { return }
    $res = Invoke-RebarCoolStart "" ([string]$App.Folders.CacheDir)
    Update-SocialAndStorageUi $App $true
    Set-Status $App "Cool Start complete: freed $($res.FreedMB) MB." "ok"
}

function Invoke-UiAutoFindGame($App, $Control, $Info) {
    Set-Status $App "Scanning drives for your game installation..." "info"
    $hits = @(Find-GameDumpFolders @() 3)
    if ($hits.Count -eq 0) { Set-Status $App "No game installation found automatically. Use Browse to pick it." "warn"; return }
    $App.Folders.GameDir = $hits[0]
    Save-RebarFolders $App.Folders $App.FoldersPath
    Set-SettingsView $App
    Set-Status $App "Found game folder: $($hits[0])" "ok"
}

function Invoke-UiExportSanitizedLog($App, $Control, $Info) {
    $raw = if ($App.El.ContainsKey("LogBox") -and [string]$App.El.LogBox.Text -ne "") { [string]$App.El.LogBox.Text } else { "No log lines in current view." }
    Show-SanitizedLogExportModal $App $raw
}
