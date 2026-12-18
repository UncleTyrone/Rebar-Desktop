# lib/WebViewMods.ps1: Embedded Edge WebView2 pane for gta6-mods.fr inside Mods -> gta6-mods.fr.
# Auto-fetches pinned Microsoft.Web.WebView2 NuGet managed assemblies into %LOCALAPPDATA%\rebar\webview2\
# on first open (never committed to repo), hooks CoreWebView2.DownloadStarting to route downloads
# into Rebar's staging + PE64/zip-slip verified mod installer with explicit confirmation.
# Pure PowerShell 5.1, ASCII only.

function Get-WebView2CacheDir {
    [IO.Path]::Combine((Get-RebarHomeDir), "webview2")
}

function Get-WebView2NugetVersion { "1.0.2903.40" }

function Get-WebView2AssemblyPaths {
    $dir = Get-WebView2CacheDir
    [pscustomobject]@{
        Dir      = $dir
        CoreDll  = [IO.Path]::Combine($dir, "Microsoft.Web.WebView2.Core.dll")
        WpfDll   = [IO.Path]::Combine($dir, "Microsoft.Web.WebView2.Wpf.dll")
        LoaderDll = [IO.Path]::Combine($dir, "WebView2Loader.dll")
    }
}

function Test-WebView2AssembliesReady {
    $p = Get-WebView2AssemblyPaths
    ([IO.File]::Exists($p.CoreDll) -and [IO.File]::Exists($p.WpfDll) -and [IO.File]::Exists($p.LoaderDll))
}

function Install-WebView2Assemblies {
    $p = Get-WebView2AssemblyPaths
    if (Test-WebView2AssembliesReady) { return $p }
    [void][IO.Directory]::CreateDirectory($p.Dir)
    $ver = Get-WebView2NugetVersion
    $url = "https://www.nuget.org/api/v2/package/Microsoft.Web.WebView2/$ver"
    $tmp = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-wv2-$ver.nupkg")
    try {
        Invoke-WebRequest -Uri $url -OutFile $tmp -Headers @{ "User-Agent" = (Get-RebarUpdateUserAgent) } -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [System.IO.Compression.ZipFile]::OpenRead($tmp)
        try {
            foreach ($entry in $zip.Entries) {
                $fn = $entry.FullName.Replace('\', '/')
                if ($fn -ieq "lib/net462/Microsoft.Web.WebView2.Core.dll") {
                    [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $p.CoreDll, $true)
                } elseif ($fn -ieq "lib/net462/Microsoft.Web.WebView2.Wpf.dll") {
                    [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $p.WpfDll, $true)
                } elseif ($fn -ieq "runtimes/win-x64/native/WebView2Loader.dll") {
                    [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $p.LoaderDll, $true)
                }
            }
        } finally { $zip.Dispose() }
    } finally {
        if ([IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } }
    }
    if (-not (Test-WebView2AssembliesReady)) { throw "WebView2 assemblies could not be extracted from NuGet." }
    $p
}

function Initialize-ModsWebViewPane($App) {
    $e = $App.El
    if (-not $e.ContainsKey("ModsBrowserHost")) { return }
    if ([bool]$App.Headless) { return }
    if ($App.ContainsKey("ModsWebView") -and $null -ne $App["ModsWebView"]) { return }
    if ($e.ContainsKey("ModsBrowserStatus")) {
        $e.ModsBrowserStatus.Text = "gta6-mods.fr uses Cloudflare protection. Click 'Load Embedded Browser' to initialize Edge WebView2 (or 'Open in Browser' and drop downloaded zips into Installed -> Install Archive)."
    }
}

function Invoke-UiModsBrowserLoad($App, $Control, $Info) {
    $e = $App.El
    if (-not $e.ContainsKey("ModsBrowserHost")) { return }
    if ($null -ne $App.ModsWebView) {
        try { $App.ModsWebView.Source = [Uri]"https://gta6-mods.fr/" } catch { }
        return
    }
    Set-Status $App "Preparing Edge WebView2 for gta6-mods.fr..." "info"
    try {
        $p = Install-WebView2Assemblies
        [void][Reflection.Assembly]::LoadFrom($p.CoreDll)
        [void][Reflection.Assembly]::LoadFrom($p.WpfDll)
        $wv = New-Object Microsoft.Web.WebView2.Wpf.WebView2
        $wv.MinHeight = 460
        $staging = [IO.Path]::Combine((Get-RebarHomeDir), "staging")
        [void][IO.Directory]::CreateDirectory($staging)
        $wv.add_CoreWebView2InitializationCompleted({
            param($sender, $args)
            if (-not $args.IsSuccess) { return }
            $sender.CoreWebView2.add_DownloadStarting({
                param($s2, $dArgs)
                try {
                    $leaf = [IO.Path]::GetFileName([string]$dArgs.ResultFilePath)
                    if ([string]::IsNullOrWhiteSpace($leaf)) { $leaf = "mod-download.zip" }
                    $dest = [IO.Path]::Combine([IO.Path]::Combine((Get-RebarHomeDir), "staging"), $leaf)
                    $dArgs.ResultFilePath = $dest
                    $dArgs.Handled = $true
                    $op = $dArgs.DownloadOperation
                    $op.add_StateChanged({
                        param($dl, $stArgs)
                        if ($dl.State.ToString() -eq "Completed") {
                            $a = Get-RebarApp
                            if ($null -ne $a) {
                                $a.Window.Dispatcher.BeginInvoke([Action]{
                                    Invoke-UiStagedWebViewModInstall $a $dl.ResultFilePath
                                })
                            }
                        }
                    })
                } catch { }
            })
        })
        $e.ModsBrowserHost.Child = $wv
        $wv.Source = [Uri]"https://gta6-mods.fr/"
        $App.ModsWebView = $wv
        if ($e.ContainsKey("ModsBrowserStatus")) {
            $e.ModsBrowserStatus.Text = "Connected to https://gta6-mods.fr/ via Edge WebView2. Downloads are intercepted into Rebar's verified mod installer."
        }
        Set-Status $App "Loaded gta6-mods.fr in embedded WebView2." "ok"
    } catch {
        if ($e.ContainsKey("ModsBrowserStatus")) {
            $e.ModsBrowserStatus.Text = "Embedded WebView2 unavailable ($($_.Exception.Message)). Use 'Open in Browser' and install downloaded archives via Installed -> Install Archive."
        }
        Set-Status $App "WebView2 load failed: $($_.Exception.Message)" "warn"
    }
}

function Invoke-UiStagedWebViewModInstall($App, [string]$DownloadedPath) {
    if (-not [IO.File]::Exists($DownloadedPath)) { return }
    $leaf = [IO.Path]::GetFileName($DownloadedPath)
    $ans = Show-RebarDialog -Owner $App.Window -Title "Install Community Mod Download" -Kind "warn" `
        -Message "Install downloaded file '$leaf' from gta6-mods.fr?" `
        -Details "Community downloads are not SHA-256 pinned. Rebar will validate PE64/AMD64 headers and block zip-slip or system-proxy DLLs before installing into your mods folder." `
        -Buttons @("Install", "Cancel")
    if ($ans -ne "Install") { return }
    try {
        $target = [IO.Path]::Combine((Get-RebarHomeDir), "mods")
        $name = [IO.Path]::GetFileNameWithoutExtension($leaf)
        $res = Install-ModArchiveOrFile $DownloadedPath $target $name $name "web" "gta6-mods.fr" $false ""
        Update-ModsView $App
        Set-Status $App "Installed $leaf ($($res.Files.Count) file(s)) from gta6-mods.fr." "ok"
    } catch {
        Set-Status $App "Community mod install blocked: $($_.Exception.Message)" "bad"
        [void](Show-RebarDialog -Owner $App.Window -Title "Mod install blocked" -Kind "warn" -Message $_.Exception.Message)
    }
}

function Invoke-UiModsBrowserOpenExternal($App, $Control, $Info) {
    try { [void][Diagnostics.Process]::Start("https://gta6-mods.fr/") } catch { }
}
