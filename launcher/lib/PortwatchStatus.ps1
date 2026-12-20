# lib/PortwatchStatus.ps1: PortWatch VI community race tracker (portwatch-vi.xyz/data/community.json)
# ported from AmericasLauncher PortStatusService, highlighting pure vodka (skuza-oss/vodka).
# Pure PowerShell 5.1, ASCII only.

function Get-PortwatchCommunityUrls {
    @(
        "https://portwatch-vi.xyz/data/community.json",
        "https://raw.githubusercontent.com/4lwayz/portwatch-vi/main/data/community.json"
    )
}

function Get-PortwatchRetiredRepos {
    @("trustno1-coder/VIctory-NVIDIA", "DexNom/VIctory")
}

function Test-RebarUpstreamBuild([string]$Key, [string]$Name, [string]$Repo) {
    # Rebar tracks skuza-oss/vodka. A name that merely contains vodka, such as vodka-rdna, is a different build.
    $repoNorm = ([string]$Repo).Trim().TrimEnd('/')
    if ($repoNorm -match '(?i)(^|/)skuza-oss/vodka$') { return $true }
    if ($repoNorm -ne "") { return $false }
    return ($Key -ieq "vodka" -or $Name -ieq "vodka")
}

function ConvertFrom-PortwatchCommunityJson([string]$Json) {
    if ([string]::IsNullOrWhiteSpace($Json)) { throw "Empty PortWatch community JSON." }
    $root = $Json | ConvertFrom-Json
    $updated = [string](Get-CatalogProp $root "updated" "")
    $buildsObj = Get-CatalogProp $root "builds" $null
    $retired = @((Get-PortwatchRetiredRepos) | ForEach-Object { $_.ToLowerInvariant() })
    $ranked = New-Object System.Collections.Generic.List[object]

    if ($null -ne $buildsObj) {
        foreach ($prop in $buildsObj.PSObject.Properties) {
            $b = $prop.Value
            if ($null -eq $b) { continue }
            $status = [string](Get-CatalogProp $b "status" "")
            if (-not $status.Equals("testing", [StringComparison]::OrdinalIgnoreCase)) { continue }
            $lab = Get-CatalogProp $b "lab" $null
            if ($null -eq $lab) { continue }
            $scoreVal = Get-CatalogProp $lab "score" $null
            if ($null -eq $scoreVal) { continue }
            $score = [double]$scoreVal
            $repo = [string](Get-CatalogProp $b "repo" "")
            if ($repo -ne "" -and ($retired -contains $repo.ToLowerInvariant())) { continue }
            $evidence = [int](Get-CatalogProp $b "withEvidence" 0)
            if ($evidence -lt 10) { continue }
            $testers = [int](Get-CatalogProp $b "testers" 0)
            $name = [string](Get-CatalogProp $b "name" $prop.Name)
            if ($name -eq "") { $name = [string]$prop.Name }
            $reached = [string](Get-CatalogProp $lab "reached" "groundwork")
            $fps = [string](Get-CatalogProp $lab "fps" "")
            $rt = [string](Get-CatalogProp $lab "rt" "")
            $isVodka = Test-RebarUpstreamBuild ([string]$prop.Name) $name $repo
            $repoUrl = if ($repo -match '^https?://') { $repo } elseif ($repo -ne "") { "https://github.com/$repo" } else { "" }
            $ranked.Add([pscustomobject]@{
                Key       = [string]$prop.Name
                Name      = $name
                Repo      = $repo
                RepoUrl   = $repoUrl
                Score     = [Math]::Round($score, 1)
                ScoreText = ([Math]::Round($score, 1)).ToString("0.0", [Globalization.CultureInfo]::InvariantCulture) + "%"
                Testers   = $testers
                Evidence  = $evidence
                Reached   = $reached
                FpsText   = $fps
                RtText    = $rt
                IsVodka   = $isVodka
                ReportUrl = "https://portwatch-vi.xyz/lab/#report/$($prop.Name)"
            })
        }
    }

    $sorted = @($ranked | Sort-Object -Property @{ Expression = "Score"; Descending = $true }, @{ Expression = "Testers"; Descending = $true })
    $race = New-Object System.Collections.Generic.List[object]
    $rank = 0
    foreach ($item in ($sorted | Select-Object -First 10)) {
        $rank++
        $race.Add([pscustomobject]@{
            Rank      = $rank
            Key       = $item.Key
            Name      = $item.Name
            Repo      = $item.Repo
            RepoUrl   = $item.RepoUrl
            Score     = $item.Score
            ScoreText = $item.ScoreText
            Testers   = $item.Testers
            Evidence  = $item.Evidence
            Reached   = $item.Reached
            FpsText   = $item.FpsText
            RtText    = $item.RtText
            IsVodka   = $item.IsVodka
            ReportUrl = $item.ReportUrl
        })
    }
    $top3List = @($sorted | Select-Object -First 3)
    $top3Avg = if ($top3List.Count -gt 0) {
        [Math]::Round((($top3List | Measure-Object -Property Score -Average).Average), 1)
    } else { 0.0 }
    $leader = if ($race.Count -gt 0) { $race[0] } else { $null }
    [pscustomobject]@{
        UpdatedAt   = $updated
        Leader      = $leader
        Top3Average = $top3Avg
        TotalRanked = $sorted.Count
        Race        = $race.ToArray()
    }
}

function Get-PortwatchCommunityReport {
    $ua = Get-RebarUpdateUserAgent
    $lastErr = $null
    foreach ($url in @(Get-PortwatchCommunityUrls)) {
        try {
            $resp = Invoke-WebRequest -Uri $url -Headers @{ "User-Agent" = $ua } -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop
            return (ConvertFrom-PortwatchCommunityJson ([string]$resp.Content))
        } catch { $lastErr = $_ }
    }
    if ($null -ne $lastErr) { throw $lastErr }
    throw "Could not fetch PortWatch community data."
}

function Start-UiPortwatchLoad($App, [switch]$Force) {
    if ([bool]$App.PortwatchLoading) { return }
    if (-not $Force -and $null -ne $App.PortwatchReport) {
        Update-PortwatchPage $App
        return
    }
    $App.PortwatchLoading = $true
    if ($App.El.ContainsKey("PortwatchSummary")) { $App.El.PortwatchSummary.Text = "Loading live community standings..." }
    if ($App.El.ContainsKey("PortwatchRefresh")) { $App.El.PortwatchRefresh.IsEnabled = $false }
    if ([bool]$App.Headless) {
        $App.PortwatchLoading = $false
        if ($App.El.ContainsKey("PortwatchRefresh")) { $App.El.PortwatchRefresh.IsEnabled = $true }
        return
    }
    Set-Status $App "Loading PortWatch standings..." "info"
    [void](Start-UiJob $App "portwatch-race" 'param() Get-PortwatchCommunityReport' @() "Complete-UiPortwatchLoad")
}

function Complete-UiPortwatchLoad($App, $Result, [string]$ErrorText) {
    $App.PortwatchLoading = $false
    if ($App.El.ContainsKey("PortwatchRefresh")) { $App.El.PortwatchRefresh.IsEnabled = $true }
    if ($ErrorText -ne "" -or $null -eq $Result) {
        if ($App.El.ContainsKey("PortwatchSummary")) {
            $App.El.PortwatchSummary.Text = "Could not load live standings. Click Refresh to try again."
        }
        Set-Status $App "PortWatch fetch failed: $ErrorText" "bad"
        return
    }
    $App.PortwatchReport = $Result
    Update-PortwatchPage $App
    Set-Status $App "Updated PortWatch standings ($($Result.Race.Count) builds)." "ok"
}

function Update-PortwatchPage($App) {
    $e = $App.El
    if (-not $e.ContainsKey("PortwatchRaceRows")) { return }
    $report = $App.PortwatchReport
    if ($null -eq $report) {
        if ($e.ContainsKey("PortwatchSummary")) {
            $e.PortwatchSummary.Text = if ([bool]$App.PortwatchLoading) { "Loading live community standings..." } else { "Standings not loaded yet." }
        }
        return
    }
    $leaderText = if ($null -ne $report.Leader) { "$($report.Leader.Name) ($($report.Leader.ScoreText))" } else { "None" }
    if ($e.ContainsKey("PortwatchSummary")) {
        $e.PortwatchSummary.Text = "Leader: $leaderText   |   Top-3 average: $($report.Top3Average)%   |   Ranked builds: $($report.TotalRanked)   |   Updated: $($report.UpdatedAt)"
    }
    $panel = $e.PortwatchRaceRows
    $panel.Children.Clear()
    foreach ($row in @($report.Race)) {
        $card = New-Object System.Windows.Controls.Border
        $card.Background = Get-UiBrush $App ($(if ($row.IsVodka) { "TealSoft" } else { "Surface" }))
        $card.BorderBrush = Get-UiBrush $App ($(if ($row.IsVodka) { "Teal" } else { "Line" }))
        $card.BorderThickness = New-Object System.Windows.Thickness(1)
        $card.Padding = New-Object System.Windows.Thickness(12, 8, 12, 8)
        $card.Margin = New-Object System.Windows.Thickness(0, 0, 0, 6)

        $grid = New-Object System.Windows.Controls.Grid
        $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = New-Object System.Windows.GridLength(36)
        $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
        $c3 = New-Object System.Windows.Controls.ColumnDefinition; $c3.Width = New-Object System.Windows.GridLength(90)
        $c4 = New-Object System.Windows.Controls.ColumnDefinition; $c4.Width = [System.Windows.GridLength]::Auto
        [void]$grid.ColumnDefinitions.Add($c1); [void]$grid.ColumnDefinitions.Add($c2); [void]$grid.ColumnDefinitions.Add($c3); [void]$grid.ColumnDefinitions.Add($c4)

        $rk = New-Object System.Windows.Controls.TextBlock
        $rk.Text = "#$($row.Rank)"
        $rk.FontWeight = [System.Windows.FontWeights]::Bold
        $rk.Foreground = Get-UiBrush $App ($(if ($row.Rank -le 3) { "Gold" } else { "Muted" }))
        $rk.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
        [System.Windows.Controls.Grid]::SetColumn($rk, 0)
        [void]$grid.Children.Add($rk)

        $info = New-Object System.Windows.Controls.StackPanel
        $nm = New-Object System.Windows.Controls.TextBlock
        $tag = if ($row.IsVodka) { "  (Rebar Upstream)" } else { "" }
        $nm.Text = "$($row.Name)$tag"
        $nm.FontWeight = [System.Windows.FontWeights]::SemiBold
        $nm.Foreground = Get-UiBrush $App ($(if ($row.IsVodka) { "Teal" } else { "Text" }))
        [void]$info.Children.Add($nm)
        $sub = New-Object System.Windows.Controls.TextBlock
        $sub.Text = "Reached: $($row.Reached)  |  Testers: $($row.Testers)  |  Reports: $($row.Evidence)"
        $sub.FontSize = 11
        $sub.Foreground = Get-UiBrush $App "Dim"
        [void]$info.Children.Add($sub)
        [System.Windows.Controls.Grid]::SetColumn($info, 1)
        [void]$grid.Children.Add($info)

        $sc = New-Object System.Windows.Controls.TextBlock
        $sc.Text = $row.ScoreText
        $sc.FontSize = 15
        $sc.FontWeight = [System.Windows.FontWeights]::Bold
        $sc.Foreground = Get-UiBrush $App "Ok"
        $sc.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
        $sc.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Right
        $sc.Margin = New-Object System.Windows.Thickness(0, 0, 12, 0)
        [System.Windows.Controls.Grid]::SetColumn($sc, 2)
        [void]$grid.Children.Add($sc)

        $btn = New-Object System.Windows.Controls.Button
        $btn.Content = "Report"
        $btn.Height = 26
        $btn.MinHeight = 26
        $btn.Padding = New-Object System.Windows.Thickness(10, 0, 10, 0)
        $btn.FontSize = 11
        $btn.Tag = $row.ReportUrl
        Add-UiHandler $btn "Click" "Invoke-UiPortwatchOpenUrl"
        [System.Windows.Controls.Grid]::SetColumn($btn, 3)
        [void]$grid.Children.Add($btn)

        $card.Child = $grid
        [void]$panel.Children.Add($card)
    }
}

function Invoke-UiPortwatchRefresh($App, $Control, $Info) {
    Start-UiPortwatchLoad $App -Force
}

function Invoke-UiPortwatchOpenUrl($App, $Control, $Info) {
    $url = if ($null -ne $Control -and [string]$Control.Tag -ne "") { [string]$Control.Tag } else { "https://portwatch-vi.xyz/" }
    if ($url -match '^https://') {
        try { [void][Diagnostics.Process]::Start($url) } catch { Set-Status $App $_.Exception.Message "bad" }
    }
}
