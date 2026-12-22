# lib/Updater.ps1: check GitHub releases for UncleTyrone/Rebar-Desktop and install the
# newest Rebar-v* zip the same way INSTALL.bat does. Plain vX.Y.Z tags are larp sync
# mirrors, not Rebar product releases. No third-party mirror. Functions only; ASCII.

function Get-RebarUpdateRepo { "UncleTyrone/Rebar-Desktop" }

function Get-RebarReleaseTagPrefix { "Rebar-" }

function Get-RebarUpdateUserAgent {
    $v = "0.0.0"
    try { $v = Get-RebarVersion } catch { }
    "Rebar-Launcher/$v (+https://github.com/UncleTyrone/Rebar-Desktop)"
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
    # Prefer the packaged zip named rebar-<version>-release.zip, then rebar.exe, then Prefer, then any non-source zip.
    $list = @($Assets)
    if ($list.Count -eq 0) { return $null }
    $pack = @($list | Where-Object { [string]$_.name -match '(?i)^rebar-.+-release\.zip$' })
    if ($pack.Count -gt 0) { return $pack[0] }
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

function Get-RebarInstallRoot {
    $override = [string]$env:REBAR_INSTALL_ROOT
    if ($override -ne "") { return $override }
    "C:\Rebar\builds"
}

function Test-RebarZipEntryName([string]$Name) {
    $n = ([string]$Name) -replace '\\', '/'
    if ($n -eq "" -or $n.StartsWith("/") -or $n -match '^[A-Za-z]:') { return $false }
    if ($n -match '(^|/)\.\.(/|$)') { return $false }
    $true
}

function Get-RebarReleaseZipLayout([string]$ZipPath) {
    if (-not [IO.File]::Exists($ZipPath)) { throw "The release zip was not found." }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        $folders = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        $hasExe = @{}
        $hasInstall = @{}
        foreach ($entry in $zip.Entries) {
            $name = [string]$entry.FullName
            if (-not (Test-RebarZipEntryName $name)) { throw "The release zip has an unsafe path: $name" }
            $norm = $name -replace '\\', '/'
            if ($norm -match '^(?i)(rebar-[^/]+-release)/(.+)$') {
                [void]$folders.Add($Matches[1])
                if ($Matches[2] -eq "rebar.exe") { $hasExe[$Matches[1]] = $true }
                if ($Matches[2] -eq "INSTALL.bat") { $hasInstall[$Matches[1]] = $true }
            }
        }
        $ready = @($folders | Where-Object { $hasExe.ContainsKey($_) -and $hasInstall.ContainsKey($_) })
        if ($ready.Count -ne 1) { throw "The release zip needs one rebar-*-release folder with INSTALL.bat and rebar.exe." }
        [pscustomobject]@{ PackageName = [string]$ready[0]; HasReadme = $true }
    } finally { $zip.Dispose() }
}

function Enable-RebarUpdateTls {
    try {
        $tls12 = [Net.SecurityProtocolType]::Tls12
        if (([Net.ServicePointManager]::SecurityProtocol -band $tls12) -eq 0) {
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor $tls12
        }
    } catch { }
}

function Get-RebarUpdateHttpError([int]$Status, [string]$Body, [string]$Fallback) {
    $text = [string]$Body
    if ($Status -eq 451 -or $text -match '(?i)Repository access blocked') {
        return "GitHub blocked the update repository."
    }
    if ($Status -eq 404) { return "The update repository was not found." }
    if ($Status -eq 403) { return "GitHub refused the update check." }
    if ($Status -eq 431) { return "GitHub refused the update request headers." }
    if ($Status -ge 400) { return "GitHub returned an error ($Status) while checking for updates." }
    if ([string]$Fallback -ne "") { return [string]$Fallback }
    "The update check failed."
}

function ConvertTo-RebarCurlArguments([string[]]$CurlArgs) {
    $quoted = foreach ($a in @($CurlArgs)) {
        $s = [string]$a
        '"' + ($s -replace '"', '\"') + '"'
    }
    [string]::Join(" ", @($quoted))
}

function Invoke-RebarCurl([string[]]$CurlArgs, [int]$TimeoutSec) {
    # Runs curl.exe and returns ExitCode, Output, Error. $null when curl.exe is missing.
    $curl = Get-Command "curl.exe" -ErrorAction SilentlyContinue
    if ($null -eq $curl) { return $null }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $curl.Source
    $psi.Arguments = ConvertTo-RebarCurlArguments $CurlArgs
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $proc = [System.Diagnostics.Process]::Start($psi)
    $out = $proc.StandardOutput.ReadToEnd()
    $err = $proc.StandardError.ReadToEnd()
    if (-not $proc.WaitForExit(($TimeoutSec + 8) * 1000)) {
        try { $proc.Kill() } catch { }
        throw "The update download timed out."
    }
    [pscustomobject]@{ ExitCode = [int]$proc.ExitCode; Output = [string]$out; Error = [string]$err }
}

function Get-RebarUpdateText([string]$Url, [int]$TimeoutSec = 20) {
    # GET a GitHub URL and return the body. Prefers curl.exe, then HttpWebRequest with TLS 1.2 and no cookies.
    if ([string]$Url -eq "") { throw "No update URL." }
    Enable-RebarUpdateTls
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("rebar-update-" + [Guid]::NewGuid().ToString("N") + ".txt")
    try {
        $curl = Invoke-RebarCurl @(
            "-sS", "-L", "--max-time", ([string]$TimeoutSec),
            "-A", (Get-RebarUpdateUserAgent),
            "-H", "Accept: application/vnd.github+json",
            "-H", "X-GitHub-Api-Version: 2022-11-28",
            "-o", $tmp,
            "-w", "%{http_code}",
            $Url
        ) $TimeoutSec
        if ($null -ne $curl) {
            $status = 0
            [void][int]::TryParse(([string]$curl.Output).Trim(), [ref]$status)
            $body = ""
            if ([IO.File]::Exists($tmp)) { $body = [IO.File]::ReadAllText($tmp) }
            if ($curl.ExitCode -eq 0 -and $status -ge 200 -and $status -lt 300) { return $body }
            $fallback = [string]$curl.Error
            if ($fallback -eq "") { $fallback = "The update check failed." }
            throw (Get-RebarUpdateHttpError $status $body $fallback)
        }
    } finally {
        if ([IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } }
    }
    $req = [System.Net.HttpWebRequest]::Create($Url)
    $req.Method = "GET"
    $req.UserAgent = Get-RebarUpdateUserAgent
    $req.Accept = "application/vnd.github+json"
    $req.Headers.Add("X-GitHub-Api-Version", "2022-11-28")
    $req.Timeout = $TimeoutSec * 1000
    $req.ReadWriteTimeout = $TimeoutSec * 1000
    $req.AllowAutoRedirect = $true
    $req.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate
    $req.CookieContainer = New-Object System.Net.CookieContainer
    try {
        $resp = $req.GetResponse()
        try {
            $reader = New-Object System.IO.StreamReader($resp.GetResponseStream())
            $json = $reader.ReadToEnd()
            $reader.Close()
            return $json
        } finally { $resp.Close() }
    } catch {
        $status = 0
        $body = ""
        try {
            $web = $_.Exception.Response
            if ($null -ne $web) {
                $status = [int]$web.StatusCode
                $reader = New-Object System.IO.StreamReader($web.GetResponseStream())
                $body = $reader.ReadToEnd()
                $reader.Close()
            }
        } catch { }
        throw (Get-RebarUpdateHttpError $status $body $_.Exception.Message)
    }
}

function Save-RebarHttpFile([string]$Url, [string]$Dest) {
    if ([string]$Url -eq "") { throw "No download URL." }
    $parent = [IO.Path]::GetDirectoryName($Dest)
    if ($parent -ne "" -and -not [IO.Directory]::Exists($parent)) { [void][IO.Directory]::CreateDirectory($parent) }
    Enable-RebarUpdateTls
    $curl = Invoke-RebarCurl @(
        "-sS", "-L", "--fail", "--max-time", "300",
        "-A", (Get-RebarUpdateUserAgent),
        "-o", $Dest,
        $Url
    ) 300
    if ($null -ne $curl) {
        if ($curl.ExitCode -eq 0 -and [IO.File]::Exists($Dest) -and (Get-Item -LiteralPath $Dest).Length -gt 0) { return $Dest }
        $why = [string]$curl.Error
        if ($why -eq "") { $why = "The release zip could not be downloaded." }
        throw $why
    }
    $req = [System.Net.HttpWebRequest]::Create($Url)
    $req.Method = "GET"
    $req.UserAgent = Get-RebarUpdateUserAgent
    $req.Timeout = 300000
    $req.ReadWriteTimeout = 300000
    $req.AllowAutoRedirect = $true
    $req.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate
    $req.CookieContainer = New-Object System.Net.CookieContainer
    $resp = $req.GetResponse()
    try {
        $src = $resp.GetResponseStream()
        $dst = [IO.File]::Create($Dest)
        try { $src.CopyTo($dst) } finally { $dst.Dispose(); $src.Dispose() }
    } finally { $resp.Close() }
    if (-not [IO.File]::Exists($Dest) -or (Get-Item -LiteralPath $Dest).Length -le 0) { throw "The release zip could not be downloaded." }
    $Dest
}

function Get-RebarGitHubReleases {
    # Newest GitHub releases for the Rebar product repository. Throws when GitHub cannot be read.
    $repo = Get-RebarUpdateRepo
    $all = New-Object System.Collections.Generic.List[object]
    for ($page = 1; $page -le 5; $page++) {
        $url = "https://api.github.com/repos/$repo/releases?per_page=100&page=$page"
        $json = Get-RebarUpdateText $url 20
        $parsed = $null
        if ([string]$json -ne "") { $parsed = $json | ConvertFrom-Json }
        $batch = @()
        if ($null -ne $parsed) { $batch = @($parsed) }
        foreach ($item in $batch) {
            if ($null -ne $item) { [void]$all.Add($item) }
        }
        if ($batch.Count -lt 100) { break }
    }
    $all.ToArray()
}

function Get-RebarDesktopShortcutPath {
    # The Rebar.lnk path on the desktop (REBAR_DESKTOP_DIR overrides the folder), or "" when there is no desktop folder.
    $desk = [string]$env:REBAR_DESKTOP_DIR
    if ($desk -eq "") { $desk = [Environment]::GetFolderPath("Desktop") }
    if ($desk -eq "" -or -not [IO.Directory]::Exists($desk)) { return "" }
    [IO.Path]::Combine($desk, "Rebar.lnk")
}

function New-RebarDesktopShortcut([string]$RebarExe) {
    # Writes (or replaces) the desktop shortcut so it points at $RebarExe. The caller asks first.
    if ([string]$env:REBAR_INSTALL_NOSHORTCUT -eq "1") { return "" }
    $lnk = Get-RebarDesktopShortcutPath
    if ($lnk -eq "") { throw "The desktop folder was not found." }
    if (Get-Command -Name New-RebarWindowsShortcut -CommandType Function -ErrorAction SilentlyContinue) {
        return (New-RebarWindowsShortcut $lnk $RebarExe)
    }
    $shell = New-Object -ComObject WScript.Shell
    $sc = $shell.CreateShortcut($lnk)
    $sc.TargetPath = $RebarExe
    $sc.Arguments = "launcher --play --exit-on-close"
    $sc.WorkingDirectory = [IO.Path]::GetDirectoryName($RebarExe)
    $sc.Description = "Rebar"
    $sc.Save()
    $lnk
}

function Install-RebarReleaseZip([string]$ZipPath, [string]$InstallRoot = "", [bool]$Shortcut = $true) {
    # Same files INSTALL.bat copies: rebar.exe, README.txt, and INSTALL.bat into <root>\<package>.
    if ($InstallRoot -eq "") { $InstallRoot = Get-RebarInstallRoot }
    $layout = Get-RebarReleaseZipLayout $ZipPath
    $name = [string]$layout.PackageName
    $dest = [IO.Path]::Combine($InstallRoot, $name)
    [void][IO.Directory]::CreateDirectory($dest)
    $stage = Join-Path ([IO.Path]::GetTempPath()) ("rebar-install-" + [Guid]::NewGuid().ToString("N"))
    [void][IO.Directory]::CreateDirectory($stage)
    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory($ZipPath, $stage)
        $srcExe = [IO.Path]::Combine($stage, $name, "rebar.exe")
        $srcReadme = [IO.Path]::Combine($stage, $name, "README.txt")
        $srcBat = [IO.Path]::Combine($stage, $name, "INSTALL.bat")
        if (-not [IO.File]::Exists($srcExe)) { throw "The unpacked zip has no $name\rebar.exe." }
        $destExe = [IO.Path]::Combine($dest, "rebar.exe")
        try {
            [IO.File]::Copy($srcExe, $destExe, $true)
        } catch {
            throw "Could not copy rebar.exe. Close Rebar and install again."
        }
        if ([IO.File]::Exists($srcReadme)) { [IO.File]::Copy($srcReadme, [IO.Path]::Combine($dest, "README.txt"), $true) }
        if ([IO.File]::Exists($srcBat)) { [IO.File]::Copy($srcBat, [IO.Path]::Combine($dest, "INSTALL.bat"), $true) }
        $lnk = ""
        if ($Shortcut) { $lnk = New-RebarDesktopShortcut $destExe }
        [pscustomobject]@{ PackageName = $name; ExePath = $destExe; Shortcut = $lnk; InstallRoot = $InstallRoot }
    } finally {
        try { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    }
}

function Install-RebarUpdate($UpdateInfo, [bool]$Shortcut = $true) {
    if ($null -eq $UpdateInfo) { throw "Check for updates first." }
    $url = [string]$UpdateInfo.AssetUrl
    if ($url -eq "") { throw "The latest release has no download." }
    if ($url -notmatch '(?i)\.zip($|\?)') { throw "The latest release download is not a zip." }
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("rebar-update-" + [Guid]::NewGuid().ToString("N") + ".zip")
    try {
        [void](Save-RebarHttpFile $url $tmp)
        $want = 0L
        if ($null -ne $UpdateInfo.PSObject.Properties["AssetSize"] -and $null -ne $UpdateInfo.AssetSize) {
            $want = [long]$UpdateInfo.AssetSize
        }
        if ($want -gt 0) {
            $got = (Get-Item -LiteralPath $tmp).Length
            if ($got -ne $want) { throw "The downloaded zip is incomplete ($got of $want bytes)." }
        }
        Install-RebarReleaseZip $tmp "" $Shortcut
    } finally {
        if ([IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } }
    }
}

function Start-RebarInstalledBuild([string]$ExePath) {
    if ([string]$ExePath -eq "" -or -not [IO.File]::Exists($ExePath)) { throw "The new build was not found." }
    $dir = [IO.Path]::GetDirectoryName($ExePath)
    Start-Process -FilePath $ExePath -ArgumentList @("launcher", "--play", "--exit-on-close") -WorkingDirectory $dir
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
    # Lists GitHub releases and picks the newest Rebar-v* tag (not plain v*). Never throws.
    param([string]$CurrentVersion = "")
    if ([string]$CurrentVersion -eq "") {
        try { $CurrentVersion = Get-RebarVersion } catch { $CurrentVersion = "0.0.0" }
    }
    $repo = Get-RebarUpdateRepo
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
        $all = @(Get-RebarGitHubReleases)
        $rel = Select-RebarProductRelease $all
        if ($null -eq $rel) {
            $result.Error = "No Rebar release found on GitHub yet."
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
        $assets = @()
        if ($null -ne $rel.PSObject.Properties["assets"] -and $null -ne $rel.assets) { $assets = @($rel.assets) }
        $asset = Get-RebarReleaseAsset $assets '(?i)rebar-.+-release\.zip$'
        if ($null -ne $asset) {
            $result.AssetUrl = [string]$asset.browser_download_url
            if ($null -ne $asset.PSObject.Properties["size"]) { $result.AssetSize = [long]$asset.size }
        }
        $sums = @($assets | Where-Object { [string]$_.name -match '(?i)SHA256SUMS|checksums' } | Select-Object -First 1)
        if ($sums.Count -gt 0) { $result.ChecksumsUrl = [string]$sums[0].browser_download_url }
        if ([bool]$result.UpdateAvailable -and ([string]$result.AssetUrl -eq "" -or [string]$result.AssetUrl -notmatch '(?i)\.zip($|\?)')) {
            $result.Error = "The latest Rebar release has no zip to install."
            $result.UpdateAvailable = $false
        }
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
            Url = "https://github.com/UncleTyrone/Rebar-Desktop/discussions"
        },
        [pscustomobject]@{
            Id = "issues"; Title = "GitHub Issues"; Detail = "Report bugs and crashes"
            Url = "https://github.com/UncleTyrone/Rebar-Desktop/issues"
        },
        [pscustomobject]@{
            Id = "releases"; Title = "Releases"; Detail = "Download the latest Rebar release"
            Url = "https://github.com/UncleTyrone/Rebar-Desktop/releases"
        }
    )
}
