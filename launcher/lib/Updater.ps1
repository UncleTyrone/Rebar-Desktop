# lib/Updater.ps1: check GitHub releases for UncleTyrone/rebar-main and offer the release
# page / asset download. Rebar's own published tags are `Rebar-vX.Y.Z` (larp's scheme with a
# Rebar- prefix); plain `vX.Y.Z` tags are larp sync mirrors, not Rebar product releases.
# No third-party mirror. Functions only; ASCII.

function Get-RebarUpdateRepo { "UncleTyrone/rebar-main" }

function Get-RebarReleaseTagPrefix { "Rebar-" }

function Get-RebarUpdateUserAgent {
    $v = "0.0.0"
    try { $v = Get-RebarVersion } catch { }
    "Rebar-Launcher/$v (+https://github.com/UncleTyrone/rebar-main)"
}

function ConvertFrom-RebarReleaseTag([string]$Tag) {
    # Strip the Rebar- product prefix and a leading v, leaving the semver (1.3.1-rc.3).
    $t = ([string]$Tag).Trim()
    if ($t -eq "") { return "" }
    $prefix = Get-RebarReleaseTagPrefix
    if ($t.Length -ge $prefix.Length -and $t.Substring(0, $prefix.Length).Equals($prefix, [StringComparison]::OrdinalIgnoreCase)) {
        $t = $t.Substring($prefix.Length)
    }
    if ($t.StartsWith("v") -or $t.StartsWith("V")) { $t = $t.Substring(1) }
    $t
}

function Test-RebarReleaseTag([string]$Tag) {
    # True for Rebar product release tags: Rebar-v1.3.1-rc.3 (optional v after the prefix).
    $t = ([string]$Tag).Trim()
    $prefix = Get-RebarReleaseTagPrefix
    if ($t.Length -lt $prefix.Length) { return $false }
    if (-not $t.Substring(0, $prefix.Length).Equals($prefix, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    $rest = $t.Substring($prefix.Length)
    if ($rest.StartsWith("v") -or $rest.StartsWith("V")) { $rest = $rest.Substring(1) }
    $rest -match '^\d+\.\d+'
}

function ConvertTo-RebarSemVer([string]$Raw) {
    $t = ConvertFrom-RebarReleaseTag $Raw
    $pre = ""
    $at = $t.IndexOf("-")
    if ($at -ge 0) { $pre = $t.Substring($at + 1); $t = $t.Substring(0, $at) }
    $parts = @($t -split '\.')
    if ($parts.Count -lt 1) { return $null }
    $major = 0; $minor = 0; $patch = 0
    if (-not [uint64]::TryParse($parts[0], [ref]$major)) { return $null }
    if ($parts.Count -ge 2 -and -not [uint64]::TryParse($parts[1], [ref]$minor)) { return $null }
    if ($parts.Count -ge 3 -and -not [uint64]::TryParse($parts[2], [ref]$patch)) { return $null }
    if ($parts.Count -gt 3) { return $null }
    [pscustomobject]@{ Major = $major; Minor = $minor; Patch = $patch; Pre = $pre; Raw = $Raw.Trim() }
}

function Compare-RebarSemVer($A, $B) {
    # Negative when A < B, 0 when equal, positive when A > B. Empty pre-release sorts after a pre.
    # A trailing -testN on the same pre line (e.g. rc.3-test1 vs rc.3) sorts before the plain tag, so
    # a test build sees the matching release tag as newer.
    if ($null -eq $A -or $null -eq $B) { return 0 }
    foreach ($field in "Major", "Minor", "Patch") {
        $d = [int64]$A.$field - [int64]$B.$field
        if ($d -ne 0) { return [int]$d }
    }
    $ap = [string]$A.Pre; $bp = [string]$B.Pre
    if ($ap -eq "" -and $bp -eq "") { return 0 }
    if ($ap -eq "") { return 1 }
    if ($bp -eq "") { return -1 }
    $aTest = $null; $bTest = $null
    if ($ap -match '^(?<base>.+)-test(?<n>\d*)$') { $aTest = [pscustomobject]@{ Base = $Matches['base']; N = $(if ($Matches['n'] -eq '') { 0 } else { [int]$Matches['n'] }) } }
    if ($bp -match '^(?<base>.+)-test(?<n>\d*)$') { $bTest = [pscustomobject]@{ Base = $Matches['base']; N = $(if ($Matches['n'] -eq '') { 0 } else { [int]$Matches['n'] }) } }
    if ($null -ne $aTest -and $null -eq $bTest -and $aTest.Base -eq $bp) { return -1 }
    if ($null -ne $bTest -and $null -eq $aTest -and $bTest.Base -eq $ap) { return 1 }
    if ($null -ne $aTest -and $null -ne $bTest -and $aTest.Base -eq $bTest.Base) {
        return [int]($aTest.N - $bTest.N)
    }
    $aParts = @($ap -split '\.')
    $bParts = @($bp -split '\.')
    $n = [Math]::Max($aParts.Count, $bParts.Count)
    for ($i = 0; $i -lt $n; $i++) {
        if ($i -ge $aParts.Count) { return -1 }
        if ($i -ge $bParts.Count) { return 1 }
        $ai = [string]$aParts[$i]; $bi = [string]$bParts[$i]
        $an = 0; $bn = 0
        $aNum = [uint64]::TryParse($ai, [ref]$an)
        $bNum = [uint64]::TryParse($bi, [ref]$bn)
        if ($aNum -and $bNum) {
            $d = [int64]$an - [int64]$bn
            if ($d -ne 0) { return [int]$d }
            continue
        }
        if ($aNum -and -not $bNum) { return -1 }
        if ($bNum -and -not $aNum) { return 1 }
        $c = [string]::CompareOrdinal($ai, $bi)
        if ($c -ne 0) { return $c }
    }
    0
}

function Get-RebarReleaseAsset($Assets, [string]$Prefer) {
    # Prefer rebar.exe (one-file Rebar releases), else a named Prefer match, else any non-source .zip.
    $list = @($Assets)
    if ($list.Count -eq 0) { return $null }
    $exe = @($list | Where-Object { [string]$_.name -match '(?i)^rebar\.exe$' })
    if ($exe.Count -gt 0) { return $exe[0] }
    $exeAny = @($list | Where-Object { [string]$_.name -match '(?i)rebar.*\.exe$' })
    if ($exeAny.Count -gt 0) { return $exeAny[0] }
    if ([string]$Prefer -ne "") {
        $prefer = @($list | Where-Object { [string]$_.name -match $Prefer })
        if ($prefer.Count -gt 0) { return $prefer[0] }
    }
    $full = @($list | Where-Object { [string]$_.name -match '(?i)\.zip$' -and [string]$_.name -notmatch '(?i)source' })
    if ($full.Count -gt 0) {
        $named = @($full | Where-Object { [string]$_.name -match '(?i)FULL' })
        if ($named.Count -gt 0) { return $named[0] }
        return $full[0]
    }
    $null
}

function Select-RebarProductRelease($Releases) {
    # Newest Rebar-v* release by semver (includes prereleases). Ignores plain v* larp sync tags.
    $best = $null
    $bestVer = $null
    foreach ($rel in @($Releases)) {
        if ($null -eq $rel) { continue }
        $tag = [string]$rel.tag_name
        if (-not (Test-RebarReleaseTag $tag)) { continue }
        $ver = ConvertTo-RebarSemVer $tag
        if ($null -eq $ver) { continue }
        if ($null -eq $bestVer -or (Compare-RebarSemVer $bestVer $ver) -lt 0) {
            $best = $rel
            $bestVer = $ver
        }
    }
    $best
}

function Get-RebarUpdateInfo {
    # Lists api.github.com/.../releases and picks the newest Rebar-v* tag (not plain v*). Never throws.
    param([string]$CurrentVersion = "")
    if ([string]$CurrentVersion -eq "") {
        try { $CurrentVersion = Get-RebarVersion } catch { $CurrentVersion = "0.0.0" }
    }
    $repo = Get-RebarUpdateRepo
    $url = "https://api.github.com/repos/$repo/releases?per_page=40"
    $result = [pscustomobject]@{
        CurrentVersion = $CurrentVersion
        LatestVersion = ""
        LatestTag = ""
        UpdateAvailable = $false
        ReleaseName = ""
        ReleaseUrl = "https://github.com/$repo/releases"
        Notes = ""
        AssetUrl = $null
        AssetSize = $null
        ChecksumsUrl = $null
        Source = "GitHub"
        Error = ""
    }
    try {
        $req = [System.Net.HttpWebRequest]::Create($url)
        $req.Method = "GET"
        $req.UserAgent = Get-RebarUpdateUserAgent
        $req.Accept = "application/vnd.github+json"
        $req.Timeout = 20000
        $req.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate
        $resp = $req.GetResponse()
        try {
            $reader = New-Object System.IO.StreamReader($resp.GetResponseStream())
            $json = $reader.ReadToEnd()
            $reader.Close()
        } finally { $resp.Close() }
        $all = @($json | ConvertFrom-Json)
        $rel = Select-RebarProductRelease $all
        if ($null -eq $rel) {
            $result.Error = "No Rebar-v* release found on GitHub (larp sync tags alone do not count)."
            return $result
        }
        $tag = [string]$rel.tag_name
        $semver = ConvertFrom-RebarReleaseTag $tag
        $result.LatestTag = $tag
        $result.LatestVersion = $semver
        if ([string]$rel.name -ne "") { $result.ReleaseName = [string]$rel.name } else { $result.ReleaseName = $tag }
        if ([string]$rel.html_url -ne "") { $result.ReleaseUrl = [string]$rel.html_url }
        if ($null -ne $rel.body) { $result.Notes = [string]$rel.body }
        $cur = ConvertTo-RebarSemVer $CurrentVersion
        $lat = ConvertTo-RebarSemVer $tag
        if ($null -ne $cur -and $null -ne $lat) {
            $result.UpdateAvailable = (Compare-RebarSemVer $cur $lat) -lt 0
        } elseif ($semver -ne "" -and $CurrentVersion -ne "") {
            $result.UpdateAvailable = -not [string]::Equals($semver, (ConvertFrom-RebarReleaseTag $CurrentVersion), [StringComparison]::OrdinalIgnoreCase)
        }
        $assets = @($rel.assets)
        $asset = Get-RebarReleaseAsset $assets '(?i)FULL.*\.zip$'
        if ($null -ne $asset) {
            $result.AssetUrl = [string]$asset.browser_download_url
            if ($null -ne $asset.PSObject.Properties["size"]) { $result.AssetSize = [long]$asset.size }
        }
        $sums = @($assets | Where-Object { [string]$_.name -match '(?i)SHA256SUMS|checksums' } | Select-Object -First 1)
        if ($sums.Count -gt 0) { $result.ChecksumsUrl = [string]$sums[0].browser_download_url }
    } catch {
        $result.Error = $_.Exception.Message
    }
    $result
}

function Open-RebarReleasePage($UpdateInfo) {
    $url = "https://github.com/$(Get-RebarUpdateRepo)/releases"
    if ($null -ne $UpdateInfo -and [string]$UpdateInfo.ReleaseUrl -ne "") { $url = [string]$UpdateInfo.ReleaseUrl }
    Start-Process $url
}

function Open-RebarReleaseAsset($UpdateInfo) {
    if ($null -eq $UpdateInfo) { Open-RebarReleasePage $null; return }
    if ([string]$UpdateInfo.AssetUrl -ne "") { Start-Process ([string]$UpdateInfo.AssetUrl); return }
    Open-RebarReleasePage $UpdateInfo
}

function Get-RebarCommunityLinks {
    @(
        [pscustomobject]@{
            Id = "fluxer"; Title = "Join Fluxer"; Detail = "Rebar community chat"
            Url = "https://fluxer.gg/ujtj7ikc"
        },
        [pscustomobject]@{
            Id = "discussions"; Title = "GitHub Discussions"; Detail = "Questions and setup help"
            Url = "https://github.com/UncleTyrone/rebar-main/discussions"
        },
        [pscustomobject]@{
            Id = "issues"; Title = "GitHub Issues"; Detail = "Bug reports with zip-logs"
            Url = "https://github.com/UncleTyrone/rebar-main/issues"
        },
        [pscustomobject]@{
            Id = "releases"; Title = "Releases"; Detail = "Download rebar.exe (Rebar-v* tags)"
            Url = "https://github.com/UncleTyrone/rebar-main/releases"
        }
    )
}
