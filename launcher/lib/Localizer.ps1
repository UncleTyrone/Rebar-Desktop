# lib/Localizer.ps1: Event-driven 19-language + RTL localization engine ported from
# AmericasLauncher, reading UTF-8 English ||| Translated tables from launcher\i18n\<code>.txt.
# Pure PowerShell 5.1, ASCII only.

function Get-SupportedLanguages {
    @(
        [pscustomobject]@{ Code = "en";      Name = "English";               Rtl = $false }
        [pscustomobject]@{ Code = "ar";      Name = "Arabic";                Rtl = $true  }
        [pscustomobject]@{ Code = "ca";      Name = "Catalan";               Rtl = $false }
        [pscustomobject]@{ Code = "de";      Name = "German";                Rtl = $false }
        [pscustomobject]@{ Code = "es";      Name = "Spanish";               Rtl = $false }
        [pscustomobject]@{ Code = "fa";      Name = "Persian";               Rtl = $true  }
        [pscustomobject]@{ Code = "fr";      Name = "French";                Rtl = $false }
        [pscustomobject]@{ Code = "gl";      Name = "Galician";              Rtl = $false }
        [pscustomobject]@{ Code = "it";      Name = "Italian";               Rtl = $false }
        [pscustomobject]@{ Code = "nl";      Name = "Dutch";                 Rtl = $false }
        [pscustomobject]@{ Code = "pl";      Name = "Polish";                Rtl = $false }
        [pscustomobject]@{ Code = "pt";      Name = "Portuguese";            Rtl = $false }
        [pscustomobject]@{ Code = "ro";      Name = "Romanian";              Rtl = $false }
        [pscustomobject]@{ Code = "ru";      Name = "Russian";               Rtl = $false }
        [pscustomobject]@{ Code = "th";      Name = "Thai";                  Rtl = $false }
        [pscustomobject]@{ Code = "tr";      Name = "Turkish";               Rtl = $false }
        [pscustomobject]@{ Code = "uk";      Name = "Ukrainian";             Rtl = $false }
        [pscustomobject]@{ Code = "zh-Hans"; Name = "Chinese (Simplified)";  Rtl = $false }
        [pscustomobject]@{ Code = "zh-Hant"; Name = "Chinese (Traditional)"; Rtl = $false }
    )
}

function Test-RtlLanguage([string]$Code) {
    $c = ([string]$Code).Trim().ToLowerInvariant()
    ($c -eq "ar" -or $c -eq "fa")
}

function Resolve-LanguageCode([string]$Code) {
    $c = ([string]$Code).Trim()
    if ($c -eq "") { return "en" }
    foreach ($l in @(Get-SupportedLanguages)) {
        if ($l.Code.Equals($c, [StringComparison]::OrdinalIgnoreCase)) { return $l.Code }
    }
    if ($c -match '(?i)^zh[-_](tw|hk|mo|hant)') { return "zh-Hant" }
    if ($c -match '(?i)^zh') { return "zh-Hans" }
    "en"
}

function Read-LocaleTable([string]$AppRoot, [string]$Code) {
    $resolved = Resolve-LanguageCode $Code
    if ($resolved -eq "en") { return @{ Code = "en"; Exact = @{}; Patterns = @() } }
    if (-not (Test-Path variable:script:LocaleCache) -or $null -eq $script:LocaleCache) { $script:LocaleCache = @{} }
    $cacheKey = "$AppRoot|$resolved"
    if ($script:LocaleCache.ContainsKey($cacheKey)) { return $script:LocaleCache[$cacheKey] }
    $exact = @{}
    $patterns = New-Object System.Collections.Generic.List[object]
    $path = [IO.Path]::Combine($AppRoot, "i18n\$resolved.txt")
    if ([IO.File]::Exists($path)) {
        $lines = [IO.File]::ReadAllLines($path, [System.Text.Encoding]::UTF8)
        foreach ($raw in $lines) {
            $line = $raw.Trim()
            if ($line -eq "" -or $line.StartsWith("#")) { continue }
            $sep = $line.IndexOf("|||")
            if ($sep -le 0) { continue }
            $en = $line.Substring(0, $sep).Trim()
            $tr = $line.Substring($sep + 3).Trim()
            if ($en -eq "" -or $tr -eq "") { continue }
            if ($en -match '\{n?\d+\}') {
                $rx = [regex]::Escape($en)
                $rx = $rx -replace '\\\{n(\d+)\}', '(\d+)'
                $rx = $rx -replace '\\\{(\d+)\}', '(.+?)'
                $spec = ($en -replace '\{n?\d+\}', '').Length
                $patterns.Add([pscustomobject]@{ Regex = ('^' + $rx + '$'); Template = $tr; Specificity = $spec })
            } else {
                $exact[$en.ToLowerInvariant()] = $tr
            }
        }
    }
    $sorted = @($patterns | Sort-Object -Property Specificity -Descending)
    $table = @{ Code = $resolved; Exact = $exact; Patterns = $sorted }
    $script:LocaleCache[$cacheKey] = $table
    $table
}

function Format-RtlIsolate([string]$Value, [bool]$IsRtl) {
    if (-not $IsRtl -or [string]$Value -eq "") { return $Value }
    ([char]0x2068) + $Value + ([char]0x2069)
}

function Get-LocalizedText([string]$Text, $Table) {
    if ([string]$Text -eq "" -or $null -eq $Table -or [string]$Table.Code -eq "en") { return $Text }
    $lead = ""
    $trail = ""
    $m = [regex]::Match($Text, '^(\s*)(.*?)(\s*)$', [System.Text.RegularExpressions.RegexOptions]::Singleline)
    $core = $Text
    if ($m.Success) { $lead = $m.Groups[1].Value; $core = $m.Groups[2].Value; $trail = $m.Groups[3].Value }
    if ($core -eq "") { return $Text }
    $key = $core.ToLowerInvariant()
    if ($Table.Exact.ContainsKey($key)) {
        return ($lead + [string]$Table.Exact[$key] + $trail)
    }
    $isRtl = Test-RtlLanguage ([string]$Table.Code)
    foreach ($p in @($Table.Patterns)) {
        $pm = [regex]::Match($core, [string]$p.Regex, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        if ($pm.Success) {
            $out = [string]$p.Template
            for ($i = 1; $i -lt $pm.Groups.Count; $i++) {
                $argVal = Format-RtlIsolate $pm.Groups[$i].Value $isRtl
                $idx = $i - 1
                $out = $out.Replace("{$idx}", $argVal).Replace("{n$idx}", $argVal)
            }
            return ($lead + $out + $trail)
        }
    }
    $Text
}

function Apply-RebarLocalization($Window, $Root, [string]$AppRoot, [string]$Code) {
    $resolved = Resolve-LanguageCode $Code
    $table = Read-LocaleTable $AppRoot $resolved
    $isRtl = Test-RtlLanguage $resolved

    if ($null -ne $Window) {
        try {
            $Window.FlowDirection = if ($isRtl) { [System.Windows.FlowDirection]::RightToLeft } else { [System.Windows.FlowDirection]::LeftToRight }
            $langTag = switch ($resolved) {
                "ar" { "ar" }
                "fa" { "fa-IR" }
                "zh-Hans" { "zh-CN" }
                "zh-Hant" { "zh-TW" }
                default { $resolved }
            }
            $Window.Language = [System.Windows.Markup.XmlLanguage]::GetLanguage($langTag)
            if ($resolved -eq "ar") {
                [System.Windows.Media.NumberSubstitution]::SetSubstitution($Window, [System.Windows.Media.NumberSubstitutionMethod]::European)
            } else {
                [System.Windows.Media.NumberSubstitution]::SetSubstitution($Window, [System.Windows.Media.NumberSubstitutionMethod]::AsCulture)
            }
        } catch { }
    }
    if ($null -eq $Root) { return $resolved }
    if (-not (Test-Path variable:script:Originals) -or $null -eq $script:Originals) { $script:Originals = New-Object 'System.Runtime.CompilerServices.ConditionalWeakTable[object,hashtable]' }

    $queue = New-Object System.Collections.Generic.Queue[object]
    $seen = New-Object System.Collections.Generic.HashSet[object]
    $queue.Enqueue($Root)
    while ($queue.Count -gt 0) {
        $el = $queue.Dequeue()
        if ($null -eq $el -or -not $seen.Add($el)) { continue }
        # Never translate log boxes, paths, or ProperName-tagged controls
        if ($el -is [System.Windows.Controls.TextBox] -or $el -is [System.Windows.Controls.RichTextBox]) { continue }
        $tagStr = if ($el -is [System.Windows.FrameworkElement] -and $null -ne $el.Tag) { [string]$el.Tag } else { "" }
        if ($tagStr -eq "ProperName") { continue }

        $map = $null
        if (-not $script:Originals.TryGetValue($el, [ref]$map)) {
            $map = @{}
            try { $script:Originals.Add($el, $map) } catch { }
        }
        if ($el -is [System.Windows.Controls.TextBlock] -and [string]$el.Text -ne "") {
            if (-not $map.ContainsKey("Text")) { $map["Text"] = [string]$el.Text }
            $orig = [string]$map["Text"]
            $el.Text = if ($resolved -eq "en") { $orig } else { Get-LocalizedText $orig $table }
        }
        if ($el -is [System.Windows.Controls.ContentControl] -and $el.Content -is [string] -and [string]$el.Content -ne "") {
            if (-not $map.ContainsKey("Content")) { $map["Content"] = [string]$el.Content }
            $orig = [string]$map["Content"]
            $el.Content = if ($resolved -eq "en") { $orig } else { Get-LocalizedText $orig $table }
        }
        if ($el -is [System.Windows.Controls.HeaderedContentControl] -and $el.Header -is [string] -and [string]$el.Header -ne "") {
            if (-not $map.ContainsKey("Header")) { $map["Header"] = [string]$el.Header }
            $orig = [string]$map["Header"]
            $el.Header = if ($resolved -eq "en") { $orig } else { Get-LocalizedText $orig $table }
        }
        if ($el -is [System.Windows.FrameworkElement] -and $el.ToolTip -is [string] -and [string]$el.ToolTip -ne "") {
            if (-not $map.ContainsKey("ToolTip")) { $map["ToolTip"] = [string]$el.ToolTip }
            $orig = [string]$map["ToolTip"]
            $el.ToolTip = if ($resolved -eq "en") { $orig } else { Get-LocalizedText $orig $table }
        }

        if ($el -is [System.Windows.DependencyObject]) {
            foreach ($child in @([System.Windows.LogicalTreeHelper]::GetChildren($el))) {
                if ($child -is [System.Windows.DependencyObject]) { $queue.Enqueue($child) }
            }
        }
    }
    $resolved
}
