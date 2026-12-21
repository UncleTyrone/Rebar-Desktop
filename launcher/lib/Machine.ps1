# lib/Machine.ps1: build discovery, file hashing, containment and DPI checks, the title id, the
# saves location, the converted-save reset and opening folders. Functions only.

# ---------------------------------------------------------------- builds

function Get-RunningRuntimeProcesses {
    # Game / preload / CLI rebar.exe processes only. The embedded launcher starts as
    # rebar.exe (no args), which then runs this PowerShell UI and waits - that host
    # must not count as "already running" or Play / Preload always refuse.
    $skip = New-Object 'System.Collections.Generic.HashSet[int]'
    [void]$skip.Add([int]$PID)
    try {
        $self = Get-CimInstance Win32_Process -Filter "ProcessId = $PID" -ErrorAction Stop
        if ($null -ne $self -and [int]$self.ParentProcessId -gt 0) {
            [void]$skip.Add([int]$self.ParentProcessId)
        }
    } catch { }
    $hostExe = [string]$env:REBAR_LAUNCHER_EXE
    @(Get-Process -Name "rebar" -ErrorAction SilentlyContinue | Where-Object {
            if ($skip.Contains([int]$_.Id)) { return $false }
            try {
                $cmd = [string](Get-CimInstance Win32_Process -Filter "ProcessId = $($_.Id)" -ErrorAction SilentlyContinue).CommandLine
                # Bare `rebar.exe` or `rebar.exe launcher` is the UI host, not a play session.
                if ($cmd -eq "" -or $cmd -match '(?i)rebar\.exe"?(\s+launcher)?\s*$') { return $false }
                if ($hostExe -ne "" -and [string]::Equals([string]$_.Path, $hostExe, [StringComparison]::OrdinalIgnoreCase)) {
                    # Host path may also appear as parent of a short-lived helper; still skip bare.
                    if ($cmd -match '(?i)rebar\.exe"?(\s+launcher)?\s*$') { return $false }
                }
            } catch { }
            $true
        })
}

function Find-SourceDirFromExe([string]$ExePath) {
    # If $ExePath is <repo>\target\{diag,release}\{rebar.exe,rebar.exe} and <repo>
    # looks like a Rust/git checkout (Cargo.toml or .git), returns <repo>; else "".
    if ($ExePath -eq "") { return "" }
    try {
        $profDir = [IO.Path]::GetDirectoryName($ExePath)
        if ([string]::IsNullOrEmpty($profDir)) { return "" }
        $prof = [IO.Path]::GetFileName($profDir)
        if ($prof -ine "diag" -and $prof -ine "release") { return "" }
        $targetDir = [IO.Path]::GetDirectoryName($profDir)
        if ([string]::IsNullOrEmpty($targetDir) -or [IO.Path]::GetFileName($targetDir) -ine "target") { return "" }
        $repoDir = [IO.Path]::GetDirectoryName($targetDir)
        if ([string]::IsNullOrEmpty($repoDir) -or -not [IO.Directory]::Exists($repoDir)) { return "" }
        if ([IO.File]::Exists([IO.Path]::Combine($repoDir, "Cargo.toml")) -or
            [IO.Directory]::Exists([IO.Path]::Combine($repoDir, ".git")) -or
            [IO.File]::Exists([IO.Path]::Combine($repoDir, ".git"))) {
            return $repoDir
        }
    } catch { }
    ""
}

function Get-RebarBuilds([string]$BuildsDir, [string]$ExtraExe = "", [string]$SourceDir = "") {
    # Every <BuildsDir>\<name>\{rebar.exe,rebar.exe}, newest first, plus compiled
    # builds under <SourceDir>\target\{diag,release}\, plus $ExtraExe when it exists and is not
    # already listed. No hashing here: that runs off the UI thread.
    $exeNames = Get-BuildExeNames
    $builds = New-Object System.Collections.Generic.List[object]
    if ($BuildsDir -ne "" -and [IO.Directory]::Exists($BuildsDir)) {
        foreach ($dir in [IO.Directory]::GetDirectories($BuildsDir)) {
            foreach ($exeName in $exeNames) {
                $exe = [IO.Path]::Combine($dir, $exeName)
                if (-not [IO.File]::Exists($exe)) { continue }
                $file = New-Object System.IO.FileInfo $exe
                $builds.Add([pscustomobject]@{ Name = $file.Directory.Name; Exe = $file.FullName; Date = $file.LastWriteTime; Size = $file.Length; Listed = $true })
            }
        }
    }
    $sorted = @($builds | Sort-Object Date -Descending)
    if ($SourceDir -ne "" -and [IO.Directory]::Exists($SourceDir)) {
        $srcName = [IO.Path]::GetFileName($SourceDir.TrimEnd("\"))
        foreach ($prof in "diag", "release") {
            foreach ($exeName in $exeNames) {
                $cand = [IO.Path]::Combine($SourceDir, "target", $prof, $exeName)
                if (-not [IO.File]::Exists($cand)) { continue }
                $file = New-Object System.IO.FileInfo $cand
                $known = @($sorted | Where-Object { [string]::Equals($_.Exe, $file.FullName, [StringComparison]::OrdinalIgnoreCase) })
                if ($known.Count -eq 0) {
                    $label = "$srcName ($prof)"
                    $sorted += [pscustomobject]@{ Name = $label; Exe = $file.FullName; Date = $file.LastWriteTime; Size = $file.Length; Listed = $false }
                }
            }
        }
    }
    if ($ExtraExe -ne "" -and [IO.File]::Exists($ExtraExe)) {
        $file = New-Object System.IO.FileInfo $ExtraExe
        $known = @($sorted | Where-Object { [string]::Equals($_.Exe, $file.FullName, [StringComparison]::OrdinalIgnoreCase) })
        if ($known.Count -eq 0) {
            $sorted += [pscustomobject]@{ Name = $file.Directory.Name; Exe = $file.FullName; Date = $file.LastWriteTime; Size = $file.Length; Listed = $false }
        }
    }
    $sorted
}

function Get-DefaultBuild($Builds) {
    # The newest build in the builds folder, else whatever there is, else $null.
    $listed = @($Builds | Where-Object { $_.Listed })
    if ($listed.Count -gt 0) { return $listed[0] }
    if (@($Builds).Count -gt 0) { return @($Builds)[0] }
    $null
}

# ---------------------------------------------------------------- hashing

function Get-FileSha256([string]$Path, $Cache = $null) {
    # The file's SHA-256 as lower-case hex. $Cache (a hashtable, synchronized when shared between
    # threads) keeps results by full path, size and last write time, so an unchanged file is never
    # hashed twice. Uses .NET only, so it also runs in a bare background runspace.
    $info = New-Object System.IO.FileInfo $Path
    if (-not $info.Exists) { throw "no file $Path" }
    $key = "{0}|{1}|{2}" -f $info.FullName.ToLowerInvariant(), $info.Length, $info.LastWriteTimeUtc.Ticks
    if ($null -ne $Cache -and $Cache.ContainsKey($key)) { return $Cache[$key] }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $stream = [IO.File]::Open($info.FullName, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try { $hash = -join ($sha.ComputeHash($stream) | ForEach-Object { $_.ToString("x2") }) }
    finally { $stream.Dispose(); $sha.Dispose() }
    if ($null -ne $Cache) { $Cache[$key] = $hash }
    $hash
}

function Start-FileHashJob([string[]]$Paths, $Cache) {
    # Hashes $Paths in a background runspace. The returned job's Results (synchronized) fills in
    # path -> hash, or path -> "error: <message>"; Handle.IsCompleted says when all are done.
    # $Cache must be a synchronized hashtable; it is shared with the caller. Stop-FileHashJob after.
    $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    $iss.Commands.Add((New-Object System.Management.Automation.Runspaces.SessionStateFunctionEntry "Get-FileSha256", ${function:Get-FileSha256}.ToString()))
    $runspace = [runspacefactory]::CreateRunspace($iss)
    $runspace.Open()
    $results = [hashtable]::Synchronized(@{})
    $ps = [powershell]::Create()
    $ps.Runspace = $runspace
    [void]$ps.AddScript({
            param([string[]]$Paths, $Cache, $Results)
            foreach ($p in $Paths) {
                try { $Results[$p] = Get-FileSha256 $p $Cache } catch { $Results[$p] = "error: $($_.Exception.Message)" }
            }
        }).AddArgument($Paths).AddArgument($Cache).AddArgument($results)
    [pscustomobject]@{ Shell = $ps; Runspace = $runspace; Handle = $ps.BeginInvoke(); Results = $results; Total = @($Paths).Count }
}

function Stop-FileHashJob {
    # Waits up to $TimeoutMs for the job, stops it if it is still going, and frees it.
    param($Job, [int]$TimeoutMs = 0)
    try {
        if ($Job.Handle.AsyncWaitHandle.WaitOne($TimeoutMs)) { [void]$Job.Shell.EndInvoke($Job.Handle) } else { $Job.Shell.Stop() }
    } finally {
        $Job.Shell.Dispose(); $Job.Runspace.Dispose()
    }
}

# ---------------------------------------------------------------- containment

function Test-ContainmentRuleName([string]$Name) {
    # Ours: "rebar-block <folder> in|out" (Set-RebarContainment.ps1) or the old launcher's
    # "cgbj-block <folder> in|out", which still count.
    $Name -like "rebar-block *" -or $Name -like "cgbj-block *"
}

function Get-ContainmentFromRules([string]$Exe, $Rules) {
    # BlockIn/BlockOut from firewall rule objects (HNetCfg.FwRule shape: Name, ApplicationName,
    # Action 0 = block, Enabled, Direction 1 = in / 2 = out, Profiles). A rule counts when it is
    # one of ours by name, enabled, blocks, covers every profile (7) and names this exact path.
    $in = $false; $out = $false
    foreach ($rule in $Rules) {
        if ($rule.Action -ne 0 -or -not $rule.Enabled) { continue }
        if (-not (Test-ContainmentRuleName ([string]$rule.Name))) { continue }
        if (-not [string]::Equals([string]$rule.ApplicationName, $Exe, [StringComparison]::OrdinalIgnoreCase)) { continue }
        if (($rule.Profiles -band 7) -ne 7) { continue }
        if ($rule.Direction -eq 1) { $in = $true } elseif ($rule.Direction -eq 2) { $out = $true }
    }
    [pscustomobject]@{ BlockIn = $in; BlockOut = $out }
}

function New-FirewallPolicy {
    # The firewall COM object (read-only use). Its own function so tests can stand in a failing one.
    New-Object -ComObject HNetCfg.FwPolicy2
}

function Get-ContainmentState([string]$Exe) {
    # The firewall rules on this exe, whether the firewall is on for the current profile, and the
    # DPI override. Read-only; works unelevated through the firewall COM object. Never throws: when
    # the firewall cannot be read (its service stopped, COM broken), the build counts as not
    # contained and Error says why, so the window still opens and Launch refuses.
    $dpi = $false
    try { $dpi = Test-DpiOverride $Exe } catch [System.Security.SecurityException] { }   # unreadable: added again at launch
    try {
        $fw = New-FirewallPolicy
        $rules = Get-ContainmentFromRules $Exe $fw.Rules
        $firewallOn = $true
        foreach ($bit in 1, 2, 4) {
            if (($fw.CurrentProfileTypes -band $bit) -ne 0 -and -not $fw.FirewallEnabled($bit)) { $firewallOn = $false }
        }
    } catch {
        return [pscustomobject]@{ BlockIn = $false; BlockOut = $false; FirewallOn = $false; Contained = $false; Dpi = $dpi; Error = $_.Exception.Message }
    }
    [pscustomobject]@{
        BlockIn = $rules.BlockIn; BlockOut = $rules.BlockOut; FirewallOn = $firewallOn
        Contained = ($rules.BlockIn -and $rules.BlockOut -and $firewallOn); Dpi = $dpi; Error = ""
    }
}

function Get-ContainmentError($State) {
    # Why the containment check itself failed, or "" (also for a state made without Error).
    if ($null -eq $State -or $null -eq $State.PSObject.Properties["Error"]) { return "" }
    [string]$State.Error
}

function Get-ContainmentProblems($State) {
    # Why a build is not cut off from the network, as short phrases; empty when it is.
    $failed = Get-ContainmentError $State
    if ($failed -ne "") { return @("check failed: $failed") }
    $missing = @()
    if (-not $State.BlockOut) { $missing += "outbound block rule" }
    if (-not $State.BlockIn) { $missing += "inbound block rule" }
    if (-not $State.FirewallOn) { $missing += "Windows Firewall is off for the current network" }
    $missing
}

# ---------------------------------------------------------------- DPI override

function Get-DpiKeyPath { "Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers" }

function Test-HighDpiValue([string]$Value) {
    $Value -match "(^|\s)HIGHDPIAWARE(\s|$)"
}

function Join-HighDpiValue([string]$Value) {
    # The AppCompat layer value with HIGHDPIAWARE added (unchanged when it is there already).
    if (Test-HighDpiValue $Value) { return $Value }
    if ($Value.Trim() -eq "") { return "~ HIGHDPIAWARE" }
    "$($Value.TrimEnd()) HIGHDPIAWARE"
}

function Test-DpiOverride([string]$Exe) {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey((Get-DpiKeyPath))
    if ($null -eq $key) { return $false }
    try { $value = [string]$key.GetValue($Exe) } finally { $key.Dispose() }
    Test-HighDpiValue $value
}

function Add-DpiOverride([string]$Exe) {
    # Without it Windows stretches the game window blurry on a scaled (for example 125%) desktop.
    # HKCU only; no admin needed.
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey((Get-DpiKeyPath))
    try {
        $value = [string]$key.GetValue($Exe)
        $wanted = Join-HighDpiValue $value
        if ($wanted -cne $value) { $key.SetValue($Exe, $wanted, [Microsoft.Win32.RegistryValueKind]::String) }
    } finally { $key.Dispose() }
}

# ---------------------------------------------------------------- title and saves

function Get-TitleId([string]$GameDir) {
    # Game/TitleId from MicrosoftGame.config next to the game exe, as 8 upper-case hex digits, or
    # "" when the file or the value is missing or not hex.
    $config = [IO.Path]::Combine($GameDir, "MicrosoftGame.config")
    if (-not [IO.File]::Exists($config)) { return "" }
    $xml = New-Object System.Xml.XmlDocument
    try { $xml.Load($config) } catch [System.Xml.XmlException] { return "" }
    $node = $xml.SelectSingleNode("/*[local-name()='Game']/*[local-name()='TitleId']")
    if ($null -eq $node) { return "" }
    $id = $node.InnerText.Trim() -replace '^0[xX]', ''
    if ($id -notmatch '^[0-9A-Fa-f]{8}$') { return "" }
    $id.ToUpperInvariant()
}

function Get-SavesDir([string]$DataDir, [string]$TitleId) {
    # <DataDir>\<TITLEID>\saves, or "" without a title id.
    if ($TitleId -eq "") { return "" }
    [IO.Path]::Combine($DataDir, $TitleId, "saves")
}

function Get-ConvertedSaveTarget([string]$DataDir, [string]$TitleId) {
    # The save container the runtime reads for the first local user:
    # <saves>\0009000000000001\00000000-0000-0000-0000-0000<titleid, lower case>.
    $saves = Get-SavesDir $DataDir $TitleId
    if ($saves -eq "") { return "" }
    [IO.Path]::Combine($saves, "0009000000000001", "00000000-0000-0000-0000-0000" + $TitleId.ToLowerInvariant())
}

function Reset-ConvertedSave([string]$SourceDir, [string]$TargetDir, [string]$AsideRoot) {
    # Puts the pristine converted save (every SARC* folder in $SourceDir) in $TargetDir; every
    # SARC* save already there is moved to $AsideRoot\<time>\ first. Call it only once every launch
    # check has passed, right before the start. Returns what it did, one line each.
    if ($TargetDir -eq "") { throw "No title id in MicrosoftGame.config, so the save folder is unknown. Pick 'Keep current saves'." }
    $pristine = @()
    if ([IO.Directory]::Exists($SourceDir)) { $pristine = @([IO.Directory]::GetDirectories($SourceDir, "SARC*")) }
    if ($pristine.Count -eq 0) { throw "No converted save (a SARC* folder) in $SourceDir. Put yours there, or pick 'Keep current saves'." }
    [void][IO.Directory]::CreateDirectory($TargetDir)
    $aside = [IO.Path]::Combine($AsideRoot, (Get-Date -Format "yyyyMMdd-HHmmss"))
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($old in [IO.Directory]::GetDirectories($TargetDir, "SARC*")) {
        [void][IO.Directory]::CreateDirectory($aside)
        $name = [IO.Path]::GetFileName($old)
        $dest = [IO.Path]::Combine($aside, $name)
        # Directory.Move cannot cross drives, and the data folder may sit on another drive.
        if ([string]::Equals([IO.Path]::GetPathRoot($old), [IO.Path]::GetPathRoot($dest), [StringComparison]::OrdinalIgnoreCase)) { [IO.Directory]::Move($old, $dest) }
        else { Copy-Item -LiteralPath $old -Destination $dest -Recurse; Remove-Item -LiteralPath $old -Recurse -Force }
        $lines.Add("moved aside: $name")
    }
    foreach ($save in $pristine) { Copy-Item -LiteralPath $save -Destination ([IO.Path]::Combine($TargetDir, [IO.Path]::GetFileName($save))) -Recurse }
    $lines.Add("in place: " + ((@([IO.Directory]::GetDirectories($TargetDir)) | ForEach-Object { [IO.Path]::GetFileName($_) }) -join ", "))
    $lines
}

# ---------------------------------------------------------------- folders

function Get-ExplorerArgument([string]$Path) {
    # The path as one quoted argument for explorer.exe. A trailing backslash would escape the
    # closing quote, so a drive root gets a "." after it.
    $clean = $Path.TrimEnd("\")
    if ($clean -match '^[A-Za-z]:$') { $clean += "\." }
    '"' + $clean + '"'
}

function Open-Folder {
    # Opens $Path in Explorer; -Create makes it first (runs, cache), else a missing folder throws.
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory = $true)][string]$Path, [switch]$Create)
    if (-not [IO.Directory]::Exists($Path)) {
        if (-not $Create) { throw "The folder $Path does not exist." }
        if ($PSCmdlet.ShouldProcess($Path, "create folder")) { [void][IO.Directory]::CreateDirectory($Path) }
    }
    if ($PSCmdlet.ShouldProcess($Path, "open in Explorer")) {
        Start-Process -FilePath "explorer.exe" -ArgumentList (Get-ExplorerArgument $Path)
    }
}

# ---------------------------------------------------------------- Direct3D 12

function Test-Direct3D12 {
    # Pure local check for Windows Direct3D 12 (feature level 12_0) support.
    # Uses Microsoft's zero-allocation D3D12CreateDevice(NULL, D3D_FEATURE_LEVEL_12_0, IID_ID3D12Device, NULL)
    # probe (returns S_FALSE = 1 >= 0 when supported). Never makes network calls and never throws.
    # Cached for the process: the Add-Type + device probe is ~200ms; -Force re-runs it (status click).
    param([string]$SystemDir = [Environment]::SystemDirectory, [switch]$Force)
    $cacheKey = [string]$SystemDir
    if (-not $Force) {
        $cached = Get-Variable -Name RebarD3d12Cache -Scope Script -ValueOnly -ErrorAction SilentlyContinue
        if ($null -ne $cached -and [string]$cached.Key -eq $cacheKey) { return $cached.Value }
    }
    $isWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
    if (-not $isWindows) {
        $r = [pscustomobject]@{ IsWindows = $false; HasDll = $false; Enabled = $false; HResult = -1; Detail = "Direct3D 12 requires Windows 10 or 11." }
        Set-Variable -Name RebarD3d12Cache -Scope Script -Value @{ Key = $cacheKey; Value = $r }
        return $r
    }
    $dllPath = ""
    if ($SystemDir -ne "") { $dllPath = [IO.Path]::Combine($SystemDir, "d3d12.dll") }
    $hasDll = ($dllPath -ne "" -and [IO.File]::Exists($dllPath))
    $r = $null
    if (-not $hasDll) {
        $r = [pscustomobject]@{ IsWindows = $true; HasDll = $false; Enabled = $false; HResult = -1; Detail = "d3d12.dll not found in System32." }
    } elseif (-not ("Rebar.D3d12Native" -as [type])) {
        $code = @'
using System;
using System.Runtime.InteropServices;
namespace Rebar {
    public static class D3d12Native {
        [DllImport("d3d12.dll", ExactSpelling = true)]
        private static extern int D3D12CreateDevice(
            IntPtr pAdapter,
            uint minimumFeatureLevel,
            ref Guid riid,
            IntPtr ppDevice);

        public static int ProbeFeatureLevel12_0() {
            Guid iid = new Guid("189819f1-1db6-4b57-be54-1821339b85f7");
            return D3D12CreateDevice(IntPtr.Zero, 0xC000u, ref iid, IntPtr.Zero);
        }
    }
}
'@
        try {
            Add-Type -TypeDefinition $code -ErrorAction Stop
        } catch {
            $r = [pscustomobject]@{ IsWindows = $true; HasDll = $true; Enabled = $false; HResult = -1; Detail = "Could not initialize Direct3D 12 probe: $($_.Exception.Message)" }
        }
    }
    if ($null -eq $r -and ("Rebar.D3d12Native" -as [type])) {
        try {
            $hr = [Rebar.D3d12Native]::ProbeFeatureLevel12_0()
            if ($hr -ge 0) {
                $r = [pscustomobject]@{ IsWindows = $true; HasDll = $true; Enabled = $true; HResult = $hr; Detail = "Direct3D 12 (feature level 12_0)" }
            } else {
                $hex = "0x{0:X8}" -f ($hr -band 0xFFFFFFFFL)
                $r = [pscustomobject]@{ IsWindows = $true; HasDll = $true; Enabled = $false; HResult = $hr; Detail = "Direct3D 12 feature level 12_0 not available (HRESULT $hex)." }
            }
        } catch [System.DllNotFoundException] {
            $r = [pscustomobject]@{ IsWindows = $true; HasDll = $false; Enabled = $false; HResult = -1; Detail = "d3d12.dll could not be loaded: $($_.Exception.Message)" }
        } catch [System.EntryPointNotFoundException] {
            $r = [pscustomobject]@{ IsWindows = $true; HasDll = $true; Enabled = $false; HResult = -1; Detail = "D3D12CreateDevice entry point not found in d3d12.dll." }
        } catch {
            $r = [pscustomobject]@{ IsWindows = $true; HasDll = $true; Enabled = $false; HResult = -1; Detail = "Direct3D 12 check failed: $($_.Exception.Message)" }
        }
    }
    Set-Variable -Name RebarD3d12Cache -Scope Script -Value @{ Key = $cacheKey; Value = $r }
    $r
}

function Get-MemoryNeededGb {
    # RAM and page file together, in GB, that the game needs at least. Past that
    # limit allocations fail and the title stops ("Failed to allocate").
    52
}

function ConvertTo-PageFileEntry([string]$Entry) {
    # One registry line: path, whether Windows manages the size, and the maximum
    # in MB when it does not. A path may hold spaces; the last two words are the
    # sizes. $null for a blank line.
    $words = @(([string]$Entry).Trim() -split '\s+' | Where-Object { $_ -ne "" })
    if ($words.Count -eq 0) { return $null }
    if ($words[0].StartsWith("?") -or $words.Count -lt 3) {
        return [pscustomobject]@{ Path = $words[0]; Managed = $true; MaxMb = 0 }
    }
    $min = 0L; $max = 0L
    $ok = [long]::TryParse($words[$words.Count - 2], [ref]$min) -and [long]::TryParse($words[$words.Count - 1], [ref]$max)
    $path = ($words[0..($words.Count - 3)] -join " ")
    if (-not $ok) { return [pscustomobject]@{ Path = ($words -join " "); Managed = $true; MaxMb = 0; Broken = $true } }
    if ($min -eq 0 -and $max -eq 0) { return [pscustomobject]@{ Path = $path; Managed = $true; MaxMb = 0 } }
    [pscustomobject]@{ Path = $path; Managed = $false; MaxMb = $max }
}

function Get-PageFileMostGb([string[]]$PagingFiles) {
    # The most the page files may grow to, in GB. -1 when Windows manages a size
    # (it grows as needed) or an entry cannot be read. 0 with no page file.
    # $null files: they could not be read.
    if ($null -eq $PagingFiles) { return -1 }
    $sum = 0.0
    foreach ($file in @($PagingFiles)) {
        $entry = ConvertTo-PageFileEntry $file
        if ($null -eq $entry) { continue }
        if ($entry.Managed -or ($entry.PSObject.Properties["Broken"] -and $entry.Broken)) { return -1 }
        $sum += $entry.MaxMb / 1024.0
    }
    $sum
}

function Get-ManagedPageFileWarning {
    # For a page file whose size Windows manages: $null when it can grow far enough,
    # else the warning. Windows grows such a file only as far as the drive's free
    # space and its own cap (three times the RAM or 4 GB, at most an eighth of the
    # drive) let it.
    param(
        [string[]]$PagingFiles,
        [double]$RamGb,
        [double]$PageNowGb,
        [scriptblock]$ReadDriveGb
    )
    if ($null -eq $PagingFiles) { return $null }
    $drives = New-Object System.Collections.Generic.List[string]
    foreach ($file in @($PagingFiles)) {
        $entry = ConvertTo-PageFileEntry $file
        if ($null -eq $entry) { continue }
        $broken = $entry.PSObject.Properties["Broken"] -and $entry.Broken
        if ($broken -or -not $entry.Managed) { return $null }
        $path = [string]$entry.Path
        if (-not $path.StartsWith("?") -and ($path.Length -lt 2 -or $path[1] -ne ':')) { return $null }
        if ($path.StartsWith("?")) {
            $drive = [Environment]::GetEnvironmentVariable("SystemDrive")
            if (-not $drive) { $drive = "C:" }
        } else {
            $drive = $path.Substring(0, 2)
        }
        if (-not $drives.Contains($drive.ToUpperInvariant())) { $drives.Add($drive.ToUpperInvariant()) }
    }
    if ($drives.Count -eq 0) { return $null }
    $free = 0.0; $cap = 0.0
    foreach ($d in $drives) {
        $gb = & $ReadDriveGb $d
        if ($null -eq $gb) { return $null }
        $free += [double]$gb[0]
        $cap += [Math]::Min([Math]::Max(3 * $RamGb, 4), [double]$gb[1] / 8)
    }
    $reach = $RamGb + [Math]::Min($PageNowGb + $free, $cap)
    if ($reach -ge (Get-MemoryNeededGb)) { return $null }
    $where = $drives -join ", "
    $byDisk = ($PageNowGb + $free) -lt $cap -and ($RamGb + $cap) -ge (Get-MemoryNeededGb)
    $room = if ($byDisk) { "{0:0} GB free there" -f $free } else { "Windows grows it to at most {0:0} GB there" -f $cap }
    $fix = if ($byDisk) {
        "free at least {0:0} GB on {1}, or put the page file on a drive with more free space (Start, type `"View advanced system settings`", then Performance: Settings, Advanced, Virtual memory: Change)" -f [Math]::Ceiling((Get-MemoryNeededGb) - $reach), $where
    } else {
        "set a page file of a fixed size instead (Start, type `"View advanced system settings`", then Performance: Settings, Advanced, Virtual memory: Change; untick `"Automatically manage`", choose `"Custom size`" with a maximum of at least {0:0} MB)" -f ([Math]::Ceiling((Get-MemoryNeededGb) - $RamGb) * 1024)
    }
    @"
Windows manages the page file's size, but it can grow only so far: Windows can give programs at most about $("{0:0}" -f $reach) GB of memory on this PC ($("{0:0}" -f $RamGb) GB of RAM, a page file of $("{0:0}" -f $PageNowGb) GB now on $where, $room).

While the game runs, the test PC uses about 48 GB of it. When Windows runs out, the game stops, often with "Failed to allocate".

Fix: $fix, then restart Windows.

Play anyway?
"@.Trim()
}

function Get-PageFilePreflightText {
    # The warning before a start, or $null when Windows can give the game enough
    # memory. $PagingFiles is the registry's "path min max" lines (MB). $ReadDriveGb
    # is called with a drive ("C:") and returns free GB, total GB, or $null.
    param(
        [double]$RamGb,
        [string[]]$PagingFiles,
        [double]$PageNowGb = 0,
        [scriptblock]$ReadDriveGb = { $null }
    )
    $most = Get-PageFileMostGb $PagingFiles
    if ($most -lt 0) { return Get-ManagedPageFileWarning $PagingFiles $RamGb $PageNowGb $ReadDriveGb }
    if (($RamGb + $most) -ge (Get-MemoryNeededGb)) { return $null }
    $file = if ($most -eq 0) { "no page file" } else { "a page file of at most {0:0} GB" -f $most }
    $needed = [Math]::Ceiling((Get-MemoryNeededGb) - $RamGb) * 1024
    @"
Windows can give programs at most $("{0:0}" -f ($RamGb + $most)) GB of memory on this PC: $("{0:0}" -f $RamGb) GB of RAM and $file.

While the game runs, the test PC uses about 48 GB of it. When Windows runs out, the game stops, often with "Failed to allocate".

Fix: Start, type "View advanced system settings", then Performance: Settings, Advanced, Virtual memory: Change. Tick "Automatically manage paging file size for all drives" (or set a maximum of at least $("{0:0}" -f $needed) MB), then restart Windows.

Play anyway?
"@.Trim()
}

function Get-LivePageFileWarning {
    # This PC's page-file warning, or $null when there is enough room or it cannot be read.
    if (-not ("Rebar.MemoryStatus" -as [type])) {
        Add-Type @"
using System;
using System.Runtime.InteropServices;
namespace Rebar {
  [StructLayout(LayoutKind.Sequential)]
  public class MemoryStatus {
    public uint Length = 64;
    public uint Load;
    public ulong TotalPhys, AvailPhys, TotalPageFile, AvailPageFile, TotalVirtual, AvailVirtual, AvailExtended;
  }
  public static class MemoryNative {
    [DllImport("kernel32.dll")] public static extern bool GlobalMemoryStatusEx(MemoryStatus s);
  }
}
"@
    }
    $s = New-Object Rebar.MemoryStatus
    if (-not [Rebar.MemoryNative]::GlobalMemoryStatusEx($s)) { return $null }
    $files = $null
    try {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey("SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management")
        if ($null -ne $key) { $files = @($key.GetValue("PagingFiles")) }
    } catch { $files = $null }
    $ram = $s.TotalPhys / 1073741824.0
    $now = [Math]::Max(0, ($s.TotalPageFile - $s.TotalPhys) / 1073741824.0)
    Get-PageFilePreflightText -RamGb $ram -PagingFiles $files -PageNowGb $now -ReadDriveGb {
        param($drive)
        try {
            $info = New-Object System.IO.DriveInfo $drive
            return @($info.AvailableFreeSpace / 1073741824.0, $info.TotalSize / 1073741824.0)
        } catch { return $null }
    }
}

function Test-WineHost {
    # Proton and Wine export wine_get_version from ntdll. Their Direct3D 12 is
    # vkd3d-proton, which does not load Microsoft's D3D12 folder.
    try {
        if (-not ("Rebar.WineNative" -as [type])) {
            Add-Type @"
using System;
using System.Runtime.InteropServices;
namespace Rebar {
  public static class WineNative {
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr GetModuleHandleW(string name);
    [DllImport("kernel32.dll", CharSet = CharSet.Ansi)] public static extern IntPtr GetProcAddress(IntPtr module, string name);
    public static bool IsWine() {
      IntPtr ntdll = GetModuleHandleW("ntdll.dll");
      return ntdll != IntPtr.Zero && GetProcAddress(ntdll, "wine_get_version") != IntPtr.Zero;
    }
  }
}
"@
        }
        return [Rebar.WineNative]::IsWine()
    } catch { return $false }
}

function Test-MicrosoftSigned([string]$Path) {
    # A valid Authenticode signature whose signer is Microsoft. A missing file is not.
    if (-not [IO.File]::Exists($Path)) { return $false }
    try {
        $sig = Get-AuthenticodeSignature -LiteralPath $Path
        if ($sig.Status -ne "Valid" -or $null -eq $sig.SignerCertificate) { return $false }
        $subject = [string]$sig.SignerCertificate.Subject
        return $subject -match 'CN=Microsoft Corporation' -or $subject -match 'O=Microsoft Corporation'
    } catch { return $false }
}

function Remove-UnsignedD3d12([string]$ExePath) {
    # Deletes D3D12\D3D12Core.dll beside $ExePath when it is not signed by Microsoft,
    # and returns the sentence to show. A signed file, a missing file, and Wine are left
    # alone ($null): Wine's Direct3D 12 does not read that folder.
    if (Test-WineHost) { return $null }
    if ([string]$ExePath -eq "" -or -not [IO.File]::Exists($ExePath)) { return $null }
    $dll = [IO.Path]::Combine([IO.Path]::GetDirectoryName($ExePath), "D3D12", "D3D12Core.dll")
    if (-not [IO.File]::Exists($dll)) { return $null }
    if (Test-MicrosoftSigned $dll) { return $null }
    Remove-Item -LiteralPath $dll -Force
    "D3D12Core.dll beside this build was not signed by Microsoft, so it was not kept (rebar.exe falls back to the Windows runtime). Copy the signed bin\D3D12 folder from the full package back if you need it."
}

# ---------------------------------------------------------------- vendor runtimes (status only)
#
# Nothing here downloads or copies anything: rebar.exe has no command that fetches the vendor
# runtimes (they come in larp's full package under bin\). The launcher only LOOKS, where rebar.exe
# looks (docs\environment-variables.md) and in the folders a user typically keeps them, and when a
# folder exists somewhere rebar.exe would not look it sets the documented switch for the launch.

function Test-RuntimeSdkFile([string[]]$Candidates) {
    foreach ($p in $Candidates) {
        if ([string]$p -ne "" -and [IO.File]::Exists($p)) { return $p }
    }
    $null
}

function Find-RuntimeSdkDll([string[]]$Dirs, [string]$Filter) {
    # The first file matching $Filter (a wildcard) in any of the folders, else $null.
    foreach ($d in $Dirs) {
        if ([string]$d -eq "" -or -not [IO.Directory]::Exists($d)) { continue }
        $hit = if ($Filter -eq "*") { @([IO.Directory]::GetFileSystemEntries($d)) | Select-Object -First 1 } else { @([IO.Directory]::GetFiles($d, $Filter)) | Select-Object -First 1 }
        if ($null -ne $hit) { return [string]$hit }
    }
    $null
}

function Get-RuntimeDocText([string]$Key) {
    # What the environment document says about a switch (its description, then its default), so the
    # "what a missing one costs" wording comes from the upstream docs. "" when the document or the row is missing.
    $row = @((Get-Reference).Catalog.Rows | Where-Object { [string]$_.key -ceq $Key } | Select-Object -First 1)
    if ($row.Count -eq 0) { return "" }
    $text = ([string]$row[0].about).Trim()
    $default = ([string]$row[0].default).Trim()
    if ($default -ne "") { $text = "$text Default: $default" }
    $text -replace '`', ''
}

function Get-RuntimeQuickstartNote {
    # The quickstart's line about running rebar.exe without shader-replace\ (an error at start),
    # when the quickstart is in the reference folder or the repository's docs; "" otherwise.
    foreach ($dir in @(@(Get-ReferenceDirs) + @([IO.Path]::GetFullPath([IO.Path]::Combine((Get-LauncherDir), "..\docs"))))) {
        if ([string]$dir -eq "") { continue }
        $f = [IO.Path]::Combine($dir, "setup-and-quickstart.md")
        if (-not [IO.File]::Exists($f)) { continue }
        $m = [regex]::Match([IO.File]::ReadAllText($f), 'Error: no replacement shaders[^`\r\n]*')
        if ($m.Success) { return "Without it rebar.exe stops at start: " + $m.Value.Trim() }
    }
    ""
}

function Get-RuntimeSdkStatus {
    # Presence of each vendor runtime for the selected rebar.exe. Read only; never downloads.
    #   -LaunchEnv the REBAR_* values the launch will set (the profile, the grid), name -> value; they
    #            count as rebar.exe will see them, and an already set name is never replaced.
    #   -Root    the Rebar folder (<Root>\bin\<runtime> is also looked in).
    #   -RebarHome where %LOCALAPPDATA%\rebar is (a test passes a temp folder).
    # Items: Id, Label, Needed ("needed" | "optional"), Present, Where (the folder or file found),
    # Source (how it was found), AutoEnv (@{ Name; Value } when the launch must set a switch for it,
    # else $null), Cost (the document's wording on what missing costs), Note (one line).
    param(
        [string]$ExePath = "",
        [string]$SourceDir = "",
        [string]$AppRoot = "",
        [string]$FidelityFxDir = "",
        $LaunchEnv = $null,
        [string]$Root = "",
        [string]$RebarHome = ""
    )
    if ($RebarHome -eq "") { $RebarHome = Get-RebarHomeDir }
    if ($null -eq $LaunchEnv) { $LaunchEnv = @{} }
    $exeDir = if ($ExePath -ne "" -and [IO.File]::Exists($ExePath)) { [IO.Path]::GetDirectoryName($ExePath) } else { "" }
    $beside = { param($name) if ($exeDir -ne "") { [IO.Path]::Combine($exeDir, $name) } else { "" } }
    $pkgBin = { param($name) if ($Root -ne "") { [IO.Path]::Combine($Root, "bin", $name) } else { "" } }
    $homeDir = { param($name) if ($RebarHome -ne "") { [IO.Path]::Combine($RebarHome, $name) } else { "" } }
    # The value a switch has for the launch: the launcher's own settings first, else the process.
    $setValue = {
        param($name)
        if ($LaunchEnv.Contains($name) -and [string]$LaunchEnv[$name] -ne "") { return [string]$LaunchEnv[$name] }
        $v = [string][Environment]::GetEnvironmentVariable($name)
        $v
    }
    $quick = Get-RuntimeQuickstartNote
    $items = New-Object System.Collections.Generic.List[object]

    # A folder runtime: Var (the switch that names it), Beside (the folder rebar.exe itself looks in),
    # Extra (folders only the launcher looks in), Filter (a file that proves it is there).
    $folderItem = {
        param($id, $label, $needed, $var, $beside, $extra, $filter, $docKey, $extraCost)
        $cost = Get-RuntimeDocText $docKey
        if ($extraCost -ne "") { $cost = "$cost $extraCost".Trim() }
        $named = & $setValue $var
        $hit = $null; $source = ""; $auto = $null
        if ($named -ne "" -and $named -ne "0") {
            $f = Find-RuntimeSdkDll @($named) $filter
            if ($null -ne $f) { $hit = [IO.Path]::GetDirectoryName($f); $source = "$var" }
        }
        if ($null -eq $hit -and $beside -ne "") {
            $f = Find-RuntimeSdkDll @($beside) $filter
            if ($null -ne $f) { $hit = $beside; $source = "beside rebar.exe" }
        }
        if ($null -eq $hit) {
            foreach ($x in @($extra)) {
                if ([string]$x.Dir -eq "") { continue }
                $f = Find-RuntimeSdkDll @([string]$x.Dir) $filter
                if ($null -ne $f) {
                    $hit = [string]$x.Dir; $source = [string]$x.Label
                    if ($var -ne "" -and $named -eq "") { $auto = [pscustomobject]@{ Name = $var; Value = $hit } }
                    break
                }
            }
        }
        $note = if ($null -ne $hit) {
            if ($null -ne $auto) { "found in $hit ($source); the launcher sets $var for the launch" }
            else { "found: $hit ($source)" }
        } else { "not found (looked for $filter beside rebar.exe$(if ($var -ne '') { ", in $var" }))" }
        $items.Add([pscustomobject]@{ Id = $id; Label = $label; Needed = $needed; Present = ($null -ne $hit); Where = $hit; Source = $source
            AutoEnv = $auto; Cost = $cost; Note = $note })
    }

    & $folderItem "dlss" "NVIDIA DLSS 310.9.16" "optional" "REBAR_DLSS_PATH" (& $beside "dlss") @(
        [pscustomobject]@{ Dir = (& $homeDir "dlss"); Label = "%LOCALAPPDATA%\rebar\dlss" }
        [pscustomobject]@{ Dir = (& $pkgBin "dlss"); Label = "<Rebar folder>\bin\dlss" }) "nvngx_dlss*.dll" "REBAR_DLSS_PATH" ""
    & $folderItem "dlss-rr" "NVIDIA DLSS Ray Reconstruction" "optional" "REBAR_DLSS_PATH" (& $beside "dlss") @(
        [pscustomobject]@{ Dir = (& $homeDir "dlss"); Label = "%LOCALAPPDATA%\rebar\dlss" }
        [pscustomobject]@{ Dir = (& $pkgBin "dlss"); Label = "<Rebar folder>\bin\dlss" }) "nvngx_dlssd.dll" "REBAR_RR" ""
    & $folderItem "dlss-latewarp" "NVIDIA Reflex 2 Frame Warp 310.7" "optional" "REBAR_LATEWARP_PATH" (& $beside "dlss") @(
        [pscustomobject]@{ Dir = (& $setValue "REBAR_DLSS_PATH"); Label = "REBAR_DLSS_PATH" }
        [pscustomobject]@{ Dir = [string]$items[0].Where; Label = "the DLSS folder" }
        [pscustomobject]@{ Dir = (& $homeDir "dlss"); Label = "%LOCALAPPDATA%\rebar\dlss" }
        [pscustomobject]@{ Dir = (& $pkgBin "dlss"); Label = "<Rebar folder>\bin\dlss" }) "nvngx_latewarp.dll" "REBAR_LATEWARP_PATH" ""
    $lw = $items[$items.Count - 1]
    if ($null -ne $lw.AutoEnv -and ($lw.Source -eq "REBAR_DLSS_PATH" -or $lw.Source -eq "the DLSS folder")) { $lw.AutoEnv = $null; $lw.Note = "found: $($lw.Where) ($($lw.Source))" }
    & $folderItem "dlss-nr" "DLSS 5 Neural Rendering (RTX 50 signed)" "optional" "REBAR_DLSS_PATH" (& $beside "dlss") @(
        [pscustomobject]@{ Dir = (& $homeDir "dlss"); Label = "%LOCALAPPDATA%\rebar\dlss" }
        [pscustomobject]@{ Dir = (& $pkgBin "dlss"); Label = "<Rebar folder>\bin\dlss" }) "nvngx_dlssnr.dll" "REBAR_DLSS_PATH" ""
    # DLSS 5 Neural Rendering (RTX 20/30/40 unsigned openNR): ONLY <exe>\dlss-nr-compat\nvngx_dlssnr.dll (hardcoded in rebar-gpu).
    $nrCompatHit = Test-RuntimeSdkFile @($(if ($exeDir -ne "") { [IO.Path]::Combine($exeDir, "dlss-nr-compat", "nvngx_dlssnr.dll") } else { "" }))
    $items.Add([pscustomobject]@{ Id = "dlss-nr-compat"; Label = "DLSS 5 Neural Rendering (RTX 20/30/40 openNR)"; Needed = "optional"; Present = ($null -ne $nrCompatHit)
        Where = $(if ($null -ne $nrCompatHit) { [IO.Path]::GetDirectoryName($nrCompatHit) } else { $null })
        Source = $(if ($null -ne $nrCompatHit) { "beside rebar.exe (dlss-nr-compat\)" } else { "" }); AutoEnv = $null
        Cost = "DLSS 5 Neural Rendering (openNR) on RTX 20/30/40 needs dlss-nr-compat\nvngx_dlssnr.dll beside rebar.exe."
        Note = $(if ($null -ne $nrCompatHit) { "found: $nrCompatHit (beside rebar.exe)" } else { "not found (rebar.exe looks only in dlss-nr-compat\ beside itself, never in dlss\)" }) })
    & $folderItem "dlss-int8" "DLSS INT8 Accelerator (RTX 20/30)" "optional" "REBAR_DLSS_INT8_DIR" (& $beside "dlss-int8") @(
        [pscustomobject]@{ Dir = (& $homeDir "dlss-int8"); Label = "%LOCALAPPDATA%\rebar\dlss-int8" }
        [pscustomobject]@{ Dir = (& $pkgBin "dlss-int8"); Label = "<Rebar folder>\bin\dlss-int8" }) "dlssg_sm86.dll" "REBAR_DLSS_INT8_DIR" ""
    & $folderItem "streamline" "NVIDIA Streamline 2.14.16 (DLSS FG + MFG)" "optional" "REBAR_STREAMLINE_DIR" "" @(
        [pscustomobject]@{ Dir = (& $beside "streamline"); Label = "beside rebar.exe (streamline)" }
        [pscustomobject]@{ Dir = (& $beside "dlss"); Label = "beside rebar.exe (dlss)" }
        [pscustomobject]@{ Dir = (& $setValue "REBAR_DLSS_PATH"); Label = "REBAR_DLSS_PATH" }
        [pscustomobject]@{ Dir = [string]$items[0].Where; Label = "the DLSS folder" }
        [pscustomobject]@{ Dir = (& $homeDir "streamline"); Label = "%LOCALAPPDATA%\rebar\streamline" }) "sl.interposer.dll" "REBAR_STREAMLINE_DIR" ""
    # Only a streamline\ folder beside rebar.exe is found by rebar.exe itself (it reads REBAR_STREAMLINE_DIR, else
    # <exe>\streamline, and nothing else: not <exe>\dlss and not REBAR_DLSS_PATH, whatever the docs say). Streamline found
    # anywhere else, the DLSS folder included, needs REBAR_STREAMLINE_DIR set for the launch, or the game
    # reports "DLSS frame generation is not installed".
    $sl = $items[$items.Count - 1]
    if ($null -ne $sl.AutoEnv -and $sl.Source -eq "beside rebar.exe (streamline)") { $sl.AutoEnv = $null; $sl.Note = "found: $($sl.Where) ($($sl.Source))" }
    $fsrExtra = @(
        [pscustomobject]@{ Dir = [string]$FidelityFxDir; Label = "the FSR folder in Settings" }
        [pscustomobject]@{ Dir = (& $homeDir "fsr"); Label = "%LOCALAPPDATA%\rebar\fsr" }
        [pscustomobject]@{ Dir = (& $pkgBin "fsr"); Label = "<Rebar folder>\bin\fsr" })
    & $folderItem "fsr" "AMD FidelityFX 2.4.0 (FSR 3/4)" "optional" "REBAR_FSR_PATH" (& $beside "fsr") $fsrExtra "amd_fidelityfx*.dll" "REBAR_FSR_PATH" ""
    & $folderItem "xess" "Intel XeSS 3.0.2 (SR + FG)" "optional" "REBAR_XESS_PATH" (& $beside "xess") @(
        [pscustomobject]@{ Dir = (& $homeDir "xess"); Label = "%LOCALAPPDATA%\rebar\xess" }
        [pscustomobject]@{ Dir = (& $pkgBin "xess"); Label = "<Rebar folder>\bin\xess" }) "libxess.dll" "REBAR_XESS_PATH" ""
    & $folderItem "sdl" "SDL3 3.4.20 (Controllers)" "optional" "REBAR_SDL_PATH" $exeDir @(
        [pscustomobject]@{ Dir = (& $homeDir "sdl"); Label = "%LOCALAPPDATA%\rebar\sdl" }
        [pscustomobject]@{ Dir = (& $pkgBin "sdl"); Label = "<Rebar folder>\bin\sdl" }) "SDL3.dll" "REBAR_SDL_PATH" ""

    # D3D12 Agility: ONLY beside rebar.exe (no switch to point elsewhere; REBAR_AGILITY=0 turns it off).
    $d3d12Hit = Test-RuntimeSdkFile @($(if ($exeDir -ne "") { [IO.Path]::Combine($exeDir, "D3D12", "D3D12Core.dll") } else { "" }))
    $off = ((& $setValue "REBAR_AGILITY") -eq "0")
    $agNote = if ($off) { "REBAR_AGILITY=0: rebar.exe runs on Windows' own D3D12 runtime" }
        elseif ($null -ne $d3d12Hit) { "found: $d3d12Hit (beside rebar.exe)" }
        else { "not found: rebar.exe falls back to Windows' own D3D12 runtime (it only looks in D3D12\ beside rebar.exe)" }
    $items.Add([pscustomobject]@{ Id = "d3d12"; Label = "D3D12 Agility SDK 1.620.2"; Needed = "optional"; Present = ($null -ne $d3d12Hit); Where = $(if ($null -ne $d3d12Hit) { [IO.Path]::GetDirectoryName($d3d12Hit) } else { $null })
        Source = $(if ($null -ne $d3d12Hit) { "beside rebar.exe" } else { "" }); AutoEnv = $null; Cost = (Get-RuntimeDocText "REBAR_AGILITY"); Note = $agNote })

    & $folderItem "shader-replace" "Replacement shaders" "needed" "REBAR_SHADER_REPLACE" (& $beside "shader-replace") @(
        [pscustomobject]@{ Dir = (& $homeDir "shader-replace"); Label = "%LOCALAPPDATA%\rebar\shader-replace" }
        [pscustomobject]@{ Dir = (& $pkgBin "shader-replace"); Label = "<Rebar folder>\bin\shader-replace" }) "*" "REBAR_SHADER_REPLACE" $quick
    $sr = $items[$items.Count - 1]
    if ((& $setValue "REBAR_SHADER_REPLACE") -eq "0") { $sr.Present = $true; $sr.Note = "REBAR_SHADER_REPLACE=0: every shader runs as translated, no folder needed" }

    # Universal MFG-Unlocker 1.7.3 (RTX 20/30/40): pure vodka loads the DLL path passed in REBAR_MFG_UNLOCKER.
    $mfgDirs = @((& $beside "mfg"), $(if ($exeDir -ne "") { [IO.Path]::Combine([IO.Path]::GetDirectoryName($exeDir), "mfg") } else { "" }),
        $(if ($Root -ne "") { [IO.Path]::Combine($Root, "mfg") } else { "" }),
        (& $homeDir "mfg"), (& $homeDir "mfg-unlocker"))
    $mfgHit = $null
    $rawMfg = & $setValue "REBAR_MFG_UNLOCKER"
    if ($rawMfg -ne "" -and $rawMfg -notin @("0", "1", "on", "off", "true", "false", "yes", "no") -and [IO.File]::Exists($rawMfg)) {
        $mfgHit = $rawMfg
    }
    foreach ($f in @("MFGUnlocker.dll", "winmm.dll")) { if ($null -eq $mfgHit) { $mfgHit = Find-RuntimeSdkDll $mfgDirs $f } }
    if ($null -eq $mfgHit -and $exeDir -ne "") { $mfgHit = Test-RuntimeSdkFile @([IO.Path]::Combine($exeDir, "winmm.dll")) }
    $items.Add([pscustomobject]@{ Id = "mfg"; Label = "Universal MFG-Unlocker 1.7.3 (RTX 20/30/40)"; Needed = "optional"; Present = ($null -ne $mfgHit)
        Where = $(if ($null -ne $mfgHit) { [IO.Path]::GetDirectoryName($mfgHit) } else { $null }); Source = $(if ($null -ne $mfgHit) { "where the launcher looks" } else { "" })
        AutoEnv = $null; Cost = (Get-RuntimeDocText "REBAR_MFG_UNLOCKER")
        Note = $(if ($null -ne $mfgHit) { "found: $mfgHit (passed via REBAR_MFG_UNLOCKER when enabled)" } else { "not found (looks in mfg\ beside rebar.exe, <Rebar folder>\mfg, and %LOCALAPPDATA%\rebar\mfg)" }) })

    # Third-party add-ons beside rebar.exe that OptiScaler's frame generation uses. Listed with the runtimes (their state,
    # where they are, how to get them) but never counted as missing: they are optional and only what you chose to use.
    $optiFound = $null; $enabler = $null
    try { if ($exeDir -ne "") { $optiFound = Find-FrameGenAddons $exeDir ""; $enabler = Find-DlssEnabler $exeDir } } catch { }
    $optiHere = $null -ne $optiFound -and [string]$optiFound.OptiScaler -ne ""
    $slReady = $exeDir -ne "" -and (Test-OptiScalerStreamlineReady $exeDir)
    $enabClash = if ($optiHere) { Get-OptiScalerEnablerConflict $exeDir } else { "" }
    $optiVer = if ($optiHere -and [string]$optiFound.OptiScalerVersion -ne "") { " (" + [string]$optiFound.OptiScalerVersion + ")" } else { "" }
    $items.Add([pscustomobject]@{ Id = "optiscaler"; Label = "OptiScaler (frame generation menu and outputs)"; Needed = "optional"; Addon = $true; Present = $optiHere
        Where = $(if ($optiHere) { $exeDir } else { $null }); Source = $(if ($optiHere) { "beside rebar.exe" } else { "" }); AutoEnv = $null
        Action = "optiscaler-download"; ActionLabel = $(if ($optiHere) { "Update" } else { "Download" })
        Cost = "OptiScaler's menu and its DLSS-G, FSR and XeSS frame generation outputs are not available (Rebar's own frame generation is not affected)."
        Note = $(if ($optiHere) { "found: $($optiFound.OptiScaler)$optiVer$(if ([string]$enabClash -ne '') { ' - CONFLICT: ' + $enabClash })" } else { "not installed. Download fetches the newest release from GitHub, checks it and installs it as dxgi.dll beside rebar.exe (not with DLSS Enabler, which includes its own OptiScaler)." }) })
    $slDir = if ($exeDir -ne "") { [IO.Path]::Combine($exeDir, "streamline") } else { "" }
    $items.Add([pscustomobject]@{ Id = "optiscaler-streamline"; Label = "OptiScaler's streamline\ folder (DLSS-G output)"; Needed = "optional"; Addon = $true; Present = $slReady
        Where = $(if ($slReady) { $slDir } else { $null }); Source = $(if ($slReady) { "beside rebar.exe" } else { "" }); AutoEnv = $null
        Action = "optiscaler-streamline"; ActionLabel = "Set up"
        Cost = "OptiScaler's DLSS-G output cannot start: it loads Streamline's DLLs and nvngx_dlssg.dll from streamline\ beside rebar.exe."
        Note = $(if ($slReady) { "found: $slDir (sl.*.dll and nvngx_dlssg.dll)" } else { "not set up (needs sl.interposer.dll and nvngx_dlssg.dll in streamline\ beside rebar.exe). Set up copies them from the Streamline and DLSS runtimes above, downloading those first when they are missing." }) })
    $enabHere = $null -ne $enabler -and [bool]$enabler.Present
    $enabNote = if ($enabHere) {
        $bits = New-Object System.Collections.Generic.List[string]
        if ([string]$enabler.Proxy -ne "") { $bits.Add("version.dll" + $(if ([string]$enabler.Version -ne "") { " " + [string]$enabler.Version } else { "" })) }
        foreach ($n in @($enabler.Files)) { $bits.Add([string]$n) }
        $tail = if ([string]$enabler.Headless -eq "") { "; dlss-enabler-headless.dll is missing, which OptiScaler needs for 5x and 6x" } else { "" }
        $inc = if ([bool]$enabler.Installed) { "; it includes its own OptiScaler (use it OR a separate OptiScaler, never both)" } else { "" }
        "found: " + ($bits -join ", ") + $tail + $inc
    } else { "not found. DLSS Enabler is its own frame generation stack and includes its own OptiScaler (0.9.4), so install it OR a separate OptiScaler, never both. Rebar cannot download it: Get it opens its page." }
    $items.Add([pscustomobject]@{ Id = "dlss-enabler"; Label = "DLSS Enabler (frame generation up to 6x)"; Needed = "optional"; Addon = $true; Present = $enabHere
        Where = $(if ($enabHere) { $exeDir } else { $null }); Source = $(if ($enabHere) { "beside rebar.exe" } else { "" }); AutoEnv = $null
        Action = "dlss-enabler-page"; ActionLabel = "Get it"
        Cost = "OptiScaler stays at 4x or less; its 5x and 6x need dlss-enabler-headless.dll."
        Note = $enabNote })

    $all = $items.ToArray()
    [pscustomobject]@{
        Home = $exeDir
        Repo = $null
        Items = $all
        Missing = @($all | Where-Object { -not $_.Present -and $null -eq $_.PSObject.Properties["Addon"] })
        MissingNeeded = @($all | Where-Object { -not $_.Present -and $_.Needed -eq "needed" })
        AutoEnv = [ordered]@{}
    }
}

function Find-RuntimesScript([string]$AppRoot = "") {
    # scripts\get\get-runtimes.ps1 of the repository layout, when it exists next to or above the launcher
    # (<launcher>\get-runtimes.ps1, <launcher>\..\scripts\get\, <launcher>\..\), or in the package of the
    # rebar.exe that started the launcher (<exe folder>\scripts\get\, REBAR_BUILD_EXE).
    # REBAR_LAUNCHER_RUNTIMES_SCRIPT names another file (for a test). "" when there is none.
    $over = [string]$env:REBAR_LAUNCHER_RUNTIMES_SCRIPT
    if ($over -ne "") { if ([IO.File]::Exists($over)) { return $over } else { return "" } }
    if ($AppRoot -eq "") { $AppRoot = Get-LauncherDir }
    $cands = New-Object System.Collections.Generic.List[string]
    foreach ($c in @([IO.Path]::Combine($AppRoot, "get-runtimes.ps1"), [IO.Path]::Combine($AppRoot, "..\scripts\get\get-runtimes.ps1"), [IO.Path]::Combine($AppRoot, "..\get-runtimes.ps1"))) { $cands.Add($c) }
    $buildExe = [string]$env:REBAR_BUILD_EXE
    if ($buildExe -ne "") {
        $exeDir = [IO.Path]::GetDirectoryName($buildExe)
        if ($exeDir) { foreach ($rel in @("scripts\get\get-runtimes.ps1", "..\scripts\get\get-runtimes.ps1")) { $cands.Add([IO.Path]::Combine($exeDir, $rel)) } }
    }
    foreach ($c in $cands) {
        $full = [IO.Path]::GetFullPath($c)
        if ([IO.File]::Exists($full)) { return $full }
    }
    ""
}

function ConvertFrom-RuntimesStatusText([string]$Text) {
    # The lines `id<TAB>state<TAB>where<TAB>detail` that get-runtimes.ps1 -Status prints. Lines that
    # do not have at least id and state are ignored.
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($line in @(([string]$Text) -split "\r?\n")) {
        if ($line.Trim() -eq "") { continue }
        $c = @($line -split "`t")
        if ($c.Count -lt 2 -or [string]$c[0] -notmatch '^[A-Za-z0-9_.-]+$') { continue }
        $rows.Add([pscustomobject]@{ Id = ([string]$c[0]).Trim(); State = ([string]$c[1]).Trim()
            Where = $(if ($c.Count -gt 2) { ([string]$c[2]).Trim() } else { "" }); Detail = $(if ($c.Count -gt 3) { (($c[3..($c.Count - 1)]) -join " ").Trim() } else { "" }) })
    }
    $rows.ToArray()
}

function Get-RuntimesScriptStatus([string]$AppRoot = "", [int]$TimeoutMs = 30000) {
    # Runs `get-runtimes.ps1 -Status` (read only: only -Status is ever passed here; fetching is
    # Start-RuntimeFetch's, on a click) and returns Path and Rows ({Id, State, Where, Detail}); $null when the script is not
    # there or does not answer. The script's ids are d3d12, dlss, streamline, fsr, mfg, shaders.
    $script = Find-RuntimesScript $AppRoot
    if ($script -eq "") { return $null }
    $ps = [IO.Path]::Combine($env:SystemRoot, "System32\WindowsPowerShell\v1.0\powershell.exe")
    if (-not [IO.File]::Exists($ps)) { return $null }
    try {
        $r = Invoke-RebarToolCapture $ps ('-NoProfile -ExecutionPolicy Bypass -File "' + $script + '" -Status') "" $TimeoutMs $null ([IO.Path]::GetDirectoryName($script))
        if ($r.TimedOut -or $r.ExitCode -ne 0) { return $null }
        $rows = @(ConvertFrom-RuntimesStatusText ([string]$r.StdOut))
        if ($rows.Count -eq 0) { return $null }
        [pscustomobject]@{ Path = $script; Rows = $rows }
    } catch { $null }
}

function Add-RuntimesScriptInfo($Status, [string]$AppRoot = "") {
    # Adds what the repository's get-runtimes.ps1 -Status says to each item of a Get-RuntimeSdkStatus
    # result (Item.Script = "state, where, detail" of the same runtime; the launcher's own check stays
    # the one that decides). The script knows "shaders" where the item is "shader-replace".
    $s = Get-RuntimesScriptStatus $AppRoot
    $Status | Add-Member -NotePropertyName ScriptPath -NotePropertyValue $(if ($null -ne $s) { [string]$s.Path } else { "" }) -Force
    foreach ($i in @($Status.Items)) { $i | Add-Member -NotePropertyName Script -NotePropertyValue "" -Force }
    if ($null -eq $s) { return $Status }
    foreach ($i in @($Status.Items)) {
        $id = if ([string]$i.Id -eq "shader-replace") { "shaders" } else { [string]$i.Id }
        $row = @($s.Rows | Where-Object { $_.Id -eq $id } | Select-Object -First 1)
        if ($row.Count -eq 0) { continue }
        $parts = @($row[0].State, $row[0].Where, $row[0].Detail) | Where-Object { [string]$_ -ne "" -and [string]$_ -ne "-" }
        $i.Script = ($parts -join ", ")
    }
    $Status
}

function Get-RuntimeLaunchWarnings($Status, $LaunchEnv, [bool]$OptiScalerDlssg = $false) {
    # The missing runtimes this launch would use (Get-RuntimeSdkStatus items + the launch's REBAR_*
    # values). Each: Item, Why (the setting that uses it). A missing runtime the settings do not use
    # is left out: FSR is not asked for when DLSS upscales.
    $get = { param($n) if ($null -ne $LaunchEnv -and $LaunchEnv.Contains($n)) { ([string]$LaunchEnv[$n]).Trim().ToLowerInvariant() } else { "" } }
    $byId = @{}
    foreach ($i in @($Status.Items)) { $byId[[string]$i.Id] = $i }
    $missing = { param($id) $byId.ContainsKey($id) -and -not $byId[$id].Present }
    $out = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    $add = {
        param($id, $why)
        if (-not (& $missing $id)) { return }
        if ($seen.ContainsKey($id)) { $seen[$id].Why += "; $why"; return }
        $w = [pscustomobject]@{ Item = $byId[$id]; Why = $why }
        $seen[$id] = $w
        $out.Add($w)
    }
    if ((& $get "REBAR_SHADER_REPLACE") -ne "0") { & $add "shader-replace" "always used (REBAR_SHADER_REPLACE=0 runs without it)" }
    if ((& $get "REBAR_AGILITY") -ne "0") { & $add "d3d12" "always used (REBAR_AGILITY=0 runs on Windows' own D3D12)" }
    $up = & $get "REBAR_UPSCALER"
    if ($up -eq "dlss" -or $up -eq "1") { & $add "dlss" "REBAR_UPSCALER=dlss" }
    elseif ($up -eq "fsr" -or $up -eq "2") { & $add "fsr" "REBAR_UPSCALER=fsr" }
    elseif ($up -eq "xess" -or $up -eq "3") { & $add "xess" "REBAR_UPSCALER=xess" }
    elseif ($up -eq "" -and (& $missing "dlss") -and (& $missing "fsr")) {
        & $add "dlss" "the upscaler (unset: DLSS, else FSR; neither is there)"
        & $add "fsr" "the upscaler (unset: DLSS, else FSR; neither is there)"
    }
    $rr = & $get "REBAR_RR"
    if ($rr -eq "1" -or $rr -eq "on" -or $rr -eq "true") { & $add "dlss-rr" "REBAR_RR=$rr (NVIDIA DLSS Ray Reconstruction)" }
    $int8 = & $get "REBAR_DLSS_INT8"
    if ($int8 -ne "" -and $int8 -notin @("0", "off", "false", "no")) { & $add "dlss-int8" "REBAR_DLSS_INT8=$int8" }
    $fg = & $get "REBAR_FRAME_GENERATOR"
    $fgOn = (Get-FrameGenerationMultiplier (& $get "REBAR_FRAME_GENERATION")) -gt 1
    $xessFg = & $get "REBAR_XESS_FG"
    if ($fg -eq "dlss" -or $fg -eq "1") { & $add "dlss" "REBAR_FRAME_GENERATOR=dlss" }
    elseif ($fg -eq "fsr" -or $fg -eq "2") { & $add "fsr" "REBAR_FRAME_GENERATOR=fsr" }
    elseif ($fg -eq "xess" -or $fg -eq "3" -or ($xessFg -match '^[234]$')) { & $add "xess" $(if ($xessFg -match '^[234]$') { "REBAR_XESS_FG=$xessFg" } else { "REBAR_FRAME_GENERATOR=xess" }) }
    elseif ($fg -eq "" -and (& $missing "dlss") -and (& $missing "fsr")) {
        foreach ($id in @("dlss", "fsr")) { & $add $id "frame generation (unset: DLSS, else FSR; neither can run)" }
    }
    # Pure vodka runs DLSS Frame Generation and Universal MFG-Unlocker through NVIDIA Streamline.
    $mfg = & $get "REBAR_MFG_UNLOCKER"
    $mfgOn = $mfg -ne "" -and $mfg -notin @("0", "off", "false", "no")
    $backend = & $get "REBAR_FG_BACKEND"
    $dlssFg = $fg -eq "dlss" -or $fg -eq "1" -or $fg -eq ""
    if ($dlssFg -and ($fgOn -or $mfgOn -or $backend -eq "streamline" -or $backend -eq "sl")) {
        $whySl = if ($backend -eq "streamline" -or $backend -eq "sl") { "REBAR_FG_BACKEND=$backend (DLSS frame generation goes through Streamline)" }
            elseif ($fgOn) { "REBAR_FRAME_GENERATION=$($LaunchEnv['REBAR_FRAME_GENERATION']) (DLSS frame generation uses NVIDIA Streamline)" }
            else { "REBAR_MFG_UNLOCKER (Universal MFG-Unlocker uses NVIDIA Streamline)" }
        & $add "streamline" $whySl
    }
    if ($mfgOn) { & $add "mfg" "REBAR_MFG_UNLOCKER=$mfg" }
    if ($OptiScalerDlssg) {
        # OptiScaler beside rebar.exe makes the frames with its DLSS-G output (OptiScaler.ini): it loads Streamline and nvngx_dlssg.dll.
        & $add "streamline" "OptiScaler.ini FGOutput=dlssg (OptiScaler loads Streamline for its DLSS-G output)"
        & $add "dlss" "OptiScaler.ini FGOutput=dlssg (OptiScaler loads nvngx_dlssg.dll)"
    }
    $out.ToArray()
}

function Get-FrameGenerationAdvice($Facts) {
    # The settings Get-SystemRecommendations gives this PC for frame generation, as one line:
    # "REBAR_UPSCALER=dlss, REBAR_FRAME_GENERATOR=dlss, REBAR_FRAME_GENERATION=4x or more, ...";
    # "" when it recommends none (no card with DLSS frame generation).
    $keys = @("REBAR_UPSCALER", "REBAR_FRAME_GENERATOR", "REBAR_FRAME_GENERATION")
    $parts = New-Object System.Collections.Generic.List[string]
    if ($null -eq $Facts) { return "" }
    $recs = @(Get-SystemRecommendations $Facts)
    if (@($recs | Where-Object { [string]$_.Key -eq "REBAR_FRAME_GENERATION" }).Count -eq 0) { return "" }
    foreach ($k in $keys) {
        foreach ($r in @($recs | Where-Object { [string]$_.Key -eq $k })) {
            $parts.Add("$($r.Key)=$($r.Value)$(if ($null -ne $r.PSObject.Properties['AtLeast'] -and [bool]$r.AtLeast) { ' or more' })")
        }
    }
    $parts.ToArray() -join ", "
}

function Get-RuntimeImpact([string]$Id, $LaunchEnv) {
    # What a missing runtime means for this launch, as one or two sentences for its warning.
    switch ($Id) {
        "streamline" { return "DLSS frame generation and Universal MFG-Unlocker will not work until NVIDIA Streamline 2.14.16 is downloaded." }
        "dlss" { return "DLSS upscaling is off (the title's own upscaler runs instead) and DLSS frame generation cannot run." }
        "dlss-rr" { return "NVIDIA DLSS Ray Reconstruction is unavailable until nvngx_dlssd.dll is downloaded." }
        "dlss-latewarp" { return "NVIDIA Reflex 2 Frame Warp is unavailable until nvngx_latewarp.dll is downloaded." }
        "dlss-nr" { return "DLSS 5 Neural Rendering (RTX 50 signed) is unavailable until nvngx_dlssnr.dll is downloaded to dlss\." }
        "dlss-nr-compat" { return "DLSS 5 Neural Rendering (RTX 20/30/40 openNR) is unavailable until nvngx_dlssnr.dll is downloaded to dlss-nr-compat\." }
        "dlss-int8" { return "DLSS INT8 Acceleration (RTX 20/30) is unavailable until dlss-int8\ is downloaded." }
        "fsr" { return "AMD FSR upscaling and FSR frame generation are off." }
        "xess" { return "Intel XeSS upscaling and XeSS frame generation are off." }
        "sdl" { return "SDL3 controller support (REBAR_DS_SDL) is unavailable." }
        "d3d12" { return "rebar.exe runs on Windows' own D3D12 runtime instead of the Agility SDK 1.620.2 it is built for: features the layer uses can be missing, and the picture can be wrong or the game can crash." }
        "shader-replace" { return "Every shader runs as translated: ray traced shadows and reflections are missing." }
        "mfg" { return "Universal MFG-Unlocker (MFGUnlocker.dll) is missing, so Multi Frame Generation cannot be unlocked on RTX 20/30/40 cards." }
    }
    ""
}

function Get-FrameGenerationSettingsWarning($LaunchEnv, $Facts) {
    # Settings that keep frame generation from working although it is asked for (no runtime is
    # missing): Streamline without Reflex, frame generation without an upscaler of the layer's,
    # DLSS frame generation on a non-NVIDIA card or RTX 20/30 without Universal MFG-Unlocker.
    $get = { param($n) if ($null -ne $LaunchEnv -and $LaunchEnv.Contains($n)) { ([string]$LaunchEnv[$n]).Trim().ToLowerInvariant() } else { "" } }
    $times = Get-FrameGenerationMultiplier (& $get "REBAR_FRAME_GENERATION")
    if ($times -le 1) { return $null }
    $problems = New-Object System.Collections.Generic.List[string]
    $fg = & $get "REBAR_FRAME_GENERATOR"
    $dlssFg = $fg -eq "dlss" -or $fg -eq "1" -or $fg -eq ""
    if ($dlssFg -and (& $get "REBAR_REFLEX") -eq "off") {
        $problems.Add("REBAR_REFLEX=off: Streamline's DLSS frame generation needs Reflex and does not turn on without it. Set REBAR_REFLEX=on or boost.")
    }
    $slBufRaw = & $get "REBAR_SL_BUFFERS"
    if ($dlssFg -and $times -ge 3 -and $slBufRaw -match '^\d+$' -and ([int]$slBufRaw) -lt ($times + 1)) {
        $needBuf = if ($times -ge 5) { 8 } else { $times + 1 }
        $problems.Add("REBAR_SL_BUFFERS=${slBufRaw} at ${times}x: raise REBAR_SL_BUFFERS=${needBuf} (or leave unset for auto) so Streamline has enough swapchain buffers.")
    }
    $up = & $get "REBAR_UPSCALER"
    if ($up -eq "off" -or $up -eq "0") {
        $problems.Add("REBAR_UPSCALER=off: frame generation takes its depth and motion vectors from the layer's upscaler (DLSS, FSR or XeSS), so with it off no frames are generated. Set REBAR_UPSCALER=dlss (NVIDIA), fsr or xess.")
    }
    $mfg = & $get "REBAR_MFG_UNLOCKER"
    $mfgOn = $mfg -ne "" -and $mfg -notin @("0", "off", "false", "no")
    $gpu = if ($null -ne $Facts) { [string]$Facts.Gpu } else { "" }
    if (($fg -eq "dlss" -or $fg -eq "1") -and $gpu -ne "" -and $gpu -notmatch 'Test GPU') {
        if ($gpu -notmatch 'NVIDIA|GeForce|RTX') {
            $problems.Add("REBAR_FRAME_GENERATOR=dlss on ${gpu}: DLSS frame generation requires an NVIDIA RTX GPU. Use REBAR_FRAME_GENERATOR=fsr (2x) or xess (2x on AMD, 2x-4x on Intel Arc).")
        } elseif ($gpu -match 'RTX\s*[23]0\d\d' -and -not $mfgOn) {
            $problems.Add("REBAR_FRAME_GENERATOR=dlss on an $(([regex]::Match($gpu, 'RTX\s*[23]0\d\d')).Value): enable Universal MFG-Unlocker (REBAR_MFG_UNLOCKER), or use REBAR_FRAME_GENERATOR=fsr or xess (2x).")
        }
    }
    if ($problems.Count -eq 0) { return $null }
    $advice = Get-FrameGenerationAdvice $Facts
    $lines = @($problems | ForEach-Object { "- $_" }) -join "`r`n"
    $msg = "Frame generation is set to ${times}x, but these settings keep it from working as it should:`r`n$lines"
    $msg += "`r`n`r`nLeft as they are, expect uneven frame pacing (stutter and judder, worst when the camera turns fast), generated frames that never reach the screen, or no frame generation at all."
    if ($advice -ne "") { $msg += "`r`n`r`nRecommended for frame generation on this PC: $advice." }
    $msg += "`r`n`r`nTo fix it: change them in Game Settings > Frame gen, or press Use recommended (Game Settings > Profile)."
    [pscustomobject]@{ Id = "frame-generation"; Title = "Frame generation will not work"; Message = $msg; Details = "" }
}

function Get-RuntimeWarning($Warnings, $LaunchEnv = $null, $Facts = $null) {
    # The before-launch warning for the missing runtimes Get-RuntimeLaunchWarnings found; $null for
    # none. Each runtime says what it is used by and what this launch loses without it
    # (Get-RuntimeImpact); with frame generation's runtimes missing, this PC's recommended frame
    # generation settings follow (Get-FrameGenerationAdvice).
    $list = @($Warnings)
    if ($list.Count -eq 0) { return $null }
    $lines = New-Object System.Collections.Generic.List[string]
    $details = New-Object System.Collections.Generic.List[string]
    $fgLost = $false
    foreach ($w in $list) {
        $line = "- $($w.Item.Label): missing. Used by $($w.Why)."
        $impact = Get-RuntimeImpact ([string]$w.Item.Id) $LaunchEnv
        if ($impact -ne "") { $line += " $impact" }
        $lines.Add($line)
        if (@("dlss", "streamline", "fsr") -contains [string]$w.Item.Id) { $fgLost = $true }
        $d = "$($w.Item.Label): $($w.Item.Note)"
        if ([string]$w.Item.Cost -ne "") { $d += " Without it: $($w.Item.Cost)" }
        $details.Add($d)
    }
    $what = if ($list.Count -eq 1) { "A runtime this launch uses is missing" } else { "$($list.Count) runtimes this launch uses are missing" }
    $slBlocks = @($list | Where-Object { [string]$_.Item.Id -eq "streamline" -and [string]$_.Why -like "REBAR_FG_BACKEND=*" }).Count -gt 0
    $title = if ($slBlocks) { "Missing runtimes: frame generation will not work" } else { "Missing runtimes" }
    $msg = "$what for the selected rebar.exe:`r`n$($lines -join "`r`n")"
    $msg += "`r`n`r`nPossible issues: the feature falls back or is off, the picture can be wrong, and the game can stall or crash."
    if ($fgLost) {
        $advice = Get-FrameGenerationAdvice $Facts
        if ($advice -ne "") { $msg += "`r`n`r`nOnce it is downloaded, frame generation also needs the right settings for this PC; Game Settings > Profile > Use recommended sets them." }
    }
    $msg += "`r`n`r`nTo fix it: Build & Tools > Runtimes > Fetch missing (it downloads each from its vendor)."
    [pscustomobject]@{ Id = "runtimes"; Title = $title; Message = $msg; Details = ($details -join "`r`n") }
}

function Get-RuntimeAutoEnvironment($Status) {
    # name -> value for the runtimes found outside rebar.exe's own search: what the launch sets.
    $t = [ordered]@{}
    foreach ($i in @($Status.Items)) { if ($null -ne $i.AutoEnv) { $t[[string]$i.AutoEnv.Name] = [string]$i.AutoEnv.Value } }
    $t
}
