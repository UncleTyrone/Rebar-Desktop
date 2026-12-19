# lib/Tools.ps1: Compile (cargo, in its own visible console) and Use this build, and Preload
# (one run with REBAR_PRELOAD=1, which makes the pipelines earlier runs listed and exits) with its per-build marker.
# Functions only. The command builders are separate from the start functions, so the tests check
# every command line without starting cargo or rebar.exe.

# ---------------------------------------------------------------- visible consoles

function Test-CmdSafePath([string]$Path) {
    # A path that can sit inside quotes on a cmd.exe command line. Quotes make & ^ ( ) [ ] literal,
    # but cmd still expands %NAME% inside them, so a path with % is refused instead of escaped.
    $Path -ne "" -and -not $Path.Contains("%") -and -not $Path.Contains('"')
}

function Start-RebarConsole([string]$WorkingDir, [string]$Command, $Environment = $null) {
    # Starts "cmd.exe /s /k <Command>" in a new visible console window and returns the cmd.exe
    # process. /k keeps the window (and its output) open after the command ends.
    # The launcher itself runs with a hidden console, so the child must be started through
    # ShellExecute to get a window of its own. ShellExecute ignores ProcessStartInfo's environment
    # and hands the child the launcher's own, so when $Environment is given the launcher's
    # REBAR_* variables are swapped for it just around the start and put back right after.
    # The child then has exactly $Environment's REBAR_* variables, as a run does.
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = [IO.Path]::Combine($env:SystemRoot, "System32\cmd.exe")
    $psi.Arguments = '/s /k "' + $Command + '"'
    $psi.WorkingDirectory = $WorkingDir
    $psi.UseShellExecute = $true
    $psi.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Normal
    $saved = @{}
    if ($null -ne $Environment) {
        $current = [Environment]::GetEnvironmentVariables()
        foreach ($k in @($current.Keys)) { if ([string]$k -like "REBAR_*") { $saved[[string]$k] = [string]$current[$k] } }
        foreach ($k in @($Environment.Keys)) { if (-not $saved.ContainsKey([string]$k)) { $saved[[string]$k] = [Environment]::GetEnvironmentVariable([string]$k) } }
    }
    try {
        foreach ($k in @($saved.Keys)) { if ($k -like "REBAR_*") { [Environment]::SetEnvironmentVariable($k, $null) } }
        if ($null -ne $Environment) { foreach ($k in @($Environment.Keys)) { [Environment]::SetEnvironmentVariable([string]$k, [string]$Environment[$k]) } }
        [System.Diagnostics.Process]::Start($psi)
    } finally {
        foreach ($k in @($saved.Keys)) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
    }
}

# ---------------------------------------------------------------- compile: prerequisites

function Find-Cargo([string]$UserProfile = $env:USERPROFILE, [string]$PathVar = $env:PATH) {
    # cargo.exe from rustup's %USERPROFILE%\.cargo\bin, else the first one on PATH, else "".
    $candidates = New-Object System.Collections.Generic.List[string]
    if ([string]$UserProfile -ne "") { $candidates.Add([IO.Path]::Combine($UserProfile, ".cargo", "bin", "cargo.exe")) }
    foreach ($dir in ([string]$PathVar -split ";")) {
        $clean = $dir.Trim().Trim('"')
        if ($clean -ne "") { try { $candidates.Add([IO.Path]::Combine($clean, "cargo.exe")) } catch [System.ArgumentException] { } }
    }
    foreach ($c in $candidates) { if ([IO.File]::Exists($c)) { return $c } }
    ""
}

function Find-Vswhere([string]$ProgramFilesX86 = ${env:ProgramFiles(x86)}, [string]$PathVar = $env:PATH) {
    # vswhere.exe, which the Visual Studio Installer puts in a fixed place, else on PATH, else "".
    $candidates = New-Object System.Collections.Generic.List[string]
    if ([string]$ProgramFilesX86 -ne "") { $candidates.Add([IO.Path]::Combine($ProgramFilesX86, "Microsoft Visual Studio", "Installer", "vswhere.exe")) }
    foreach ($dir in ([string]$PathVar -split ";")) {
        $clean = $dir.Trim().Trim('"')
        if ($clean -ne "") { try { $candidates.Add([IO.Path]::Combine($clean, "vswhere.exe")) } catch [System.ArgumentException] { } }
    }
    foreach ($c in $candidates) { if ([IO.File]::Exists($c)) { return $c } }
    ""
}

function Get-MsvcInstallPath([string]$Vswhere) {
    # The newest Visual Studio (or Build Tools) install that has the MSVC x64 C++ tools, from
    # vswhere, or "". Read-only. Run through ProcessStartInfo, not &, because PowerShell 5.1 turns
    # a native program's stderr into a terminating error under ErrorAction Stop.
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Vswhere
    $psi.Arguments = "-latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath -format value -nologo"
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardError = $true; $psi.RedirectStandardOutput = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    try {
        $err = $p.StandardError.ReadToEndAsync()
        $out = $p.StandardOutput.ReadToEnd()
        [void]$err.Wait(15000)
        if (-not $p.WaitForExit(15000) -or $p.ExitCode -ne 0) { return "" }
    } finally { $p.Dispose() }
    $first = @($out -split "`r?`n" | Where-Object { $_.Trim() -ne "" } | Select-Object -First 1)
    if ($first.Count -eq 0) { return "" }
    $first[0].Trim()
}

function Test-MsvcTools([string]$InstallPath) {
    # True when <InstallPath>\VC\Tools\MSVC holds at least one toolset version folder.
    if ([string]$InstallPath -eq "") { return $false }
    $msvc = [IO.Path]::Combine($InstallPath, "VC", "Tools", "MSVC")
    [IO.Directory]::Exists($msvc) -and @([IO.Directory]::GetDirectories($msvc)).Count -gt 0
}

function Get-CompileMissing {
    # What Compile still needs, one sentence each; empty when it can start. The lookups default to
    # this PC; the tests pass fake folders and a fake vswhere answer ($MsvcQuery: vswhere path in,
    # install path out) so nothing real is run.
    param(
        [string]$SourceDir,
        [string]$UserProfile = $env:USERPROFILE,
        [string]$PathVar = $env:PATH,
        [string]$ProgramFilesX86 = ${env:ProgramFiles(x86)},
        [scriptblock]$MsvcQuery = { param([string]$Vswhere) Get-MsvcInstallPath $Vswhere }
    )
    $missing = New-Object System.Collections.Generic.List[string]
    if ([string]$SourceDir -eq "") { $missing.Add("Source folder: not set. Choose a Rebar source folder in Settings.") }
    elseif (-not [IO.Directory]::Exists($SourceDir)) { $missing.Add("Source folder: $SourceDir does not exist.") }
    else {
        foreach ($name in "Cargo.toml", "rust-toolchain.toml") {
            if (-not [IO.File]::Exists([IO.Path]::Combine($SourceDir, $name))) { $missing.Add("$name not found in $SourceDir") }
        }
    }
    if ((Find-Cargo $UserProfile $PathVar) -eq "") { $missing.Add("cargo: not in %USERPROFILE%\.cargo\bin or on PATH. Install Rust with rustup.") }
    $vswhere = Find-Vswhere $ProgramFilesX86 $PathVar
    if ($vswhere -eq "") { $missing.Add("vswhere.exe: the Visual Studio Installer is not installed. Install Visual Studio Build Tools with the C++ workload.") }
    elseif (-not (Test-MsvcTools ([string](& $MsvcQuery $vswhere)))) { $missing.Add("MSVC C++ build tools: no Visual Studio install has them. Add 'Desktop development with C++' (MSVC x64) in the Visual Studio Installer.") }
    $missing.ToArray()
}

# ---------------------------------------------------------------- compile: command and start

function Get-CompileProfiles { @("diag", "release") }

function Get-CompileArguments([string]$CompileProfile = "diag") {
    # cargo's arguments for one profile. diag has the diagnostics feature that Advanced logging
    # needs; release caps its log at info.
    switch -CaseSensitive ($CompileProfile) {
        "diag" { return "build --locked --profile diag -p rebar --features diagnostics" }
        "release" { return "build --locked --release -p rebar" }
    }
    throw "Unknown compile profile '$CompileProfile' (diag or release)."
}

function Get-CompileOutput([string]$SourceDir, [string]$CompileProfile = "diag") {
    # Where cargo puts rebar.exe for this profile: target\diag or target\release.
    [void](Get-CompileArguments $CompileProfile)
    [IO.Path]::Combine($SourceDir, "target", $CompileProfile, "rebar.exe")
}

function Get-CompileCommandLine([string]$CargoExe, [string]$CompileProfile = "diag") {
    # The command for Start-RebarConsole (run from SourceDir). cargo may fetch crates here; that
    # is the launcher's one network use, in this visible console the user started.
    "title Rebar compile $CompileProfile & `"$CargoExe`" $(Get-CompileArguments $CompileProfile) & echo. & echo When cargo says Finished, press Use this build in Rebar. You can close this window."
}

function Start-Compile($Folders, [string]$CompileProfile = "diag") {
    # Checks the prerequisites, then starts cargo in a visible console from SourceDir. Returns
    # Problems (empty when it started), the console Process and the Output exe path.
    $result = [pscustomobject]@{ Problems = @(); Process = $null; Output = "" }
    $problems = @(Get-CompileMissing ([string]$Folders.SourceDir))
    $cargo = Find-Cargo
    if ($problems.Count -eq 0 -and -not (Test-CmdSafePath $cargo)) { $problems = @("cargo's path has a % in it, which a console command line cannot hold: $cargo") }
    if ($problems.Count -gt 0) { $result.Problems = $problems; return $result }
    $result.Output = Get-CompileOutput $Folders.SourceDir $CompileProfile
    # rustup's proxies and build scripts may call cargo or rustc by name, so its folder goes first
    # on the child's PATH when PATH lacks it.
    $saved = $env:PATH
    $bin = [IO.Path]::GetDirectoryName($cargo)
    try {
        if (-not (@($env:PATH -split ";") -contains $bin)) { $env:PATH = "$bin;$env:PATH" }
        $result.Process = Start-RebarConsole $Folders.SourceDir (Get-CompileCommandLine $cargo $CompileProfile)
    } finally { $env:PATH = $saved }
    $result
}

# ---------------------------------------------------------------- compile: Use this build

function Get-GitShortHash([string]$Dir) {
    # The first 7 hex digits of HEAD's commit in the clone at $Dir, read from the .git files (git
    # itself need not be installed), or "". Follows a worktree's ".git" file, loose refs and
    # packed-refs.
    try {
        $dotGit = [IO.Path]::Combine($Dir, ".git")
        if ([IO.File]::Exists($dotGit)) {
            $line = ([IO.File]::ReadAllText($dotGit)).Trim()
            if ($line -notmatch '^gitdir:\s*(.+)$') { return "" }
            $gitDir = $Matches[1].Trim()
            if (-not [IO.Path]::IsPathRooted($gitDir)) { $gitDir = [IO.Path]::GetFullPath([IO.Path]::Combine($Dir, $gitDir)) }
        } elseif ([IO.Directory]::Exists($dotGit)) { $gitDir = $dotGit }
        else { return "" }
        $headPath = [IO.Path]::Combine($gitDir, "HEAD")
        if (-not [IO.File]::Exists($headPath)) { return "" }
        $head = ([IO.File]::ReadAllText($headPath)).Trim()
        if ($head -match '^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$') { return $head.Substring(0, 7).ToLowerInvariant() }
        if ($head -notmatch '^ref:\s*(\S+)$') { return "" }
        $ref = $Matches[1]
        # A worktree keeps its HEAD but shares refs with the main clone named in "commondir".
        $refDirs = @($gitDir)
        $commonFile = [IO.Path]::Combine($gitDir, "commondir")
        if ([IO.File]::Exists($commonFile)) {
            $common = ([IO.File]::ReadAllText($commonFile)).Trim()
            if (-not [IO.Path]::IsPathRooted($common)) { $common = [IO.Path]::GetFullPath([IO.Path]::Combine($gitDir, $common)) }
            $refDirs += $common
        }
        foreach ($rd in $refDirs) {
            $loose = [IO.Path]::Combine($rd, ($ref -replace '/', '\'))
            if ([IO.File]::Exists($loose)) {
                $sha = ([IO.File]::ReadAllText($loose)).Trim()
                if ($sha -match '^[0-9a-fA-F]{40}') { return $sha.Substring(0, 7).ToLowerInvariant() }
            }
            $packed = [IO.Path]::Combine($rd, "packed-refs")
            if ([IO.File]::Exists($packed)) {
                foreach ($l in [IO.File]::ReadAllLines($packed)) {
                    if ($l -match '^([0-9a-fA-F]{40}) (\S+)$' -and $Matches[2] -ceq $ref) { return $Matches[1].Substring(0, 7).ToLowerInvariant() }
                }
            }
        }
    } catch [System.IO.IOException] { return "" } catch [System.UnauthorizedAccessException] { return "" }
    ""
}

function Get-CompiledBuildName([string]$SourceDir, [string]$CompileProfile, [datetime]$Now = (Get-Date)) {
    # <source folder name>-<git short hash, or yyyyMMdd-HHmm when there is none>-<profile>.
    [void](Get-CompileArguments $CompileProfile)
    $source = [IO.Path]::GetFileName($SourceDir.TrimEnd("\"))
    $id = Get-GitShortHash $SourceDir
    if ($id -eq "") { $id = $Now.ToString("yyyyMMdd-HHmm") }
    "$source-$id-$CompileProfile"
}

function Import-CompiledBuild([string]$SourceDir, [string]$CompileProfile, [string]$BuildsDir, [datetime]$Now = (Get-Date)) {
    # "Use this build": copies target\<profile>\rebar.exe to <BuildsDir>\<name>\rebar.exe and
    # returns Name, Exe and Reused. Same SHA under that name is reused; a different exe overwrites
    # the folder in place (no -2/-3 suffixes). The new path has no firewall rules yet: the UI shows
    # it as not blocked, with the Block button.
    $output = Get-CompileOutput $SourceDir $CompileProfile
    if (-not [IO.File]::Exists($output)) { throw "No compiled build at $output. Wait for cargo to say Finished, or look in its window for the error." }
    $exeName = [IO.Path]::GetFileName($output)
    $name = Get-CompiledBuildName $SourceDir $CompileProfile $Now
    $sha = Get-FileSha256 $output
    $dir = [IO.Path]::Combine($BuildsDir, $name)
    $exe = [IO.Path]::Combine($dir, $exeName)
    if ([IO.File]::Exists($exe) -and (Get-FileSha256 $exe) -eq $sha) {
        return [pscustomobject]@{ Name = $name; Exe = $exe; Reused = $true }
    }
    if ([IO.Directory]::Exists($dir)) {
        [IO.Directory]::Delete($dir, $true)
    }
    [void][IO.Directory]::CreateDirectory($dir)
    [IO.File]::Copy($output, $exe)
    [pscustomobject]@{ Name = $name; Exe = $exe; Reused = $false }
}

# ---------------------------------------------------------------- preload shaders: marker

function Get-PreloadSteps { @("pipelines") }

function Get-PreloadMarkerPath($Folders) { [IO.Path]::Combine([string]$Folders.CacheDir, "rebar-preload.json") }

function Get-PreloadStatusPath($Folders) {
    # The preload console appends each step's name here when that step succeeds; Update-Preload
    # moves it into the marker.
    [IO.Path]::Combine([string]$Folders.CacheDir, "rebar-preload.status")
}

function Read-PreloadMarker([string]$Path) {
    # The marker as step -> @{ Sha256; At }. A missing or broken file is an empty marker, never an
    # error: at worst Preload offers to run again.
    $marker = @{}
    if (-not [IO.File]::Exists($Path)) { return $marker }
    try { $json = Read-JsonFile $Path } catch { return $marker }
    if ($null -eq $json -or $json -isnot [pscustomobject]) { return $marker }
    foreach ($step in Get-PreloadSteps) {
        $prop = $json.PSObject.Properties[$step]
        if ($null -eq $prop -or $prop.Value -isnot [pscustomobject]) { continue }
        $sha = $prop.Value.PSObject.Properties["sha256"]
        $at = $prop.Value.PSObject.Properties["at"]
        if ($null -eq $sha -or [string]$sha.Value -notmatch '^[0-9a-f]{64}$') { continue }
        $marker[$step] = @{ Sha256 = [string]$sha.Value; At = $(if ($null -ne $at) { [string]$at.Value } else { "" }) }
    }
    $marker
}

function Write-PreloadStep([string]$Path, [string]$Step, [string]$Sha256, [datetime]$Now = (Get-Date)) {
    # Records that $Step finished for the build with this SHA-256; the other step is kept.
    if ((Get-PreloadSteps) -notcontains $Step) { throw "Unknown preload step '$Step'." }
    $marker = Read-PreloadMarker $Path
    $marker[$Step] = @{ Sha256 = $Sha256.ToLowerInvariant(); At = $Now.ToString("yyyy-MM-ddTHH:mm:ss") }
    $out = [ordered]@{}
    foreach ($s in Get-PreloadSteps) {
        if ($marker.ContainsKey($s)) { $out[$s] = [ordered]@{ sha256 = $marker[$s].Sha256; at = $marker[$s].At } }
    }
    $dir = [IO.Path]::GetDirectoryName($Path)
    if (-not [string]::IsNullOrEmpty($dir)) { [void][IO.Directory]::CreateDirectory($dir) }
    Write-JsonFile $out $Path
}

function Get-PreloadDone($Marker, [string]$Sha256) {
    # Which steps the marker records for this build. Done is the button's "Done for this build".
    $sha = $Sha256.ToLowerInvariant()
    $pipelines = $Marker.ContainsKey("pipelines") -and $Marker["pipelines"].Sha256 -eq $sha
    [pscustomobject]@{ Pipelines = $pipelines; Done = $pipelines }
}

# ---------------------------------------------------------------- preload shaders: command and start

function Get-PrepareModes { @("full", "balanced", "fast") }

function Get-PrepareShadersArguments([string]$GameDir, [string]$Mode = "balanced", [string]$Console = "series-s") {
    # Offline shader preparation: rebar.exe prepare-shaders "<GameDir>" --prepare-mode <mode> --console <id>.
    $m = ([string]$Mode).Trim().ToLowerInvariant()
    if ((Get-PrepareModes) -notcontains $m) { $m = "balanced" }
    $c = ([string]$Console).Trim().ToLowerInvariant()
    $c = Get-EngineConsole $c
    if ($c -ne "series-s" -and $c -ne "series-x") { $c = "series-s" }
    'prepare-shaders "' + $GameDir + '" --prepare-mode ' + $m + ' --console ' + $c
}

function Get-PrepareShadersCommandLine([string]$Exe, [string]$GameDir, [string]$Mode = "balanced", [string]$Console = "series-s") {
    $argsText = Get-PrepareShadersArguments $GameDir $Mode $Console
    "title Rebar prepare shaders ($Mode) & `"$Exe`" $argsText & echo. & echo Prepare shaders ended. You can close this window."
}

function Get-PreloadCommandLine([string]$Exe, [string]$ArgumentsText, [string]$StatusPath) {
    # The command for Start-RebarConsole: the normal run command line (rebar.exe run <game exe>
    # ...), which with REBAR_PRELOAD=1 in its environment only makes the pipelines earlier runs
    # listed and exits; the step name is appended to $StatusPath when it exits 0.
    "title Rebar preload & (`"$Exe`" $ArgumentsText && echo pipelines>>`"$StatusPath`") & echo. & echo Preload ended. Rebar shows the result; you can close this window."
}

function Get-PreloadProblems($Settings, $Folders, $Containment, [bool]$GameRunning = $false, $HeldLocks = @()) {
    # Why Preload cannot start, as sentences; empty when it can. $Containment is
    # Get-ContainmentState's answer for the selected build ($null when there is no build): the
    # same rule as Launch, every rebar.exe the launcher starts is cut off from the network.
    # $HeldLocks is Get-HeldLocks' answer: no preload while another job holds the PC.
    $problems = New-Object System.Collections.Generic.List[string]
    $exe = [string]$Settings.Exe
    if ($GameRunning) { $problems.Add("Another rebar.exe is already running (a game or an earlier preload). Wait for it to end, then preload.") }
    foreach ($p in @(Get-LockProblems $HeldLocks "preload")) { $problems.Add($p) }
    if ($exe -eq "" -or -not [IO.File]::Exists($exe)) { $problems.Add("Pick a build: no rebar.exe selected.") }
    elseif ([string]::Equals([IO.Path]::GetFileName($exe), (Get-GameExeName), [StringComparison]::OrdinalIgnoreCase)) {
        $problems.Add("Wrong exe selected: game_scarlett_master.exe belongs in Settings -> Game folder. Pick rebar.exe as the Build.")
    }
    elseif (-not ($Settings.Contains("ContainmentBypass") -and [bool]$Settings.ContainmentBypass) -and ($null -eq $Containment -or -not $Containment.Contained)) {
        $why = if ($null -eq $Containment) { "not checked" } else { (Get-ContainmentProblems $Containment) -join ", " }
        $problems.Add("Not preloading: this build is not cut off from the network ($why). Press Block network (admin), then check again.")
    }
    $gameExe = [IO.Path]::Combine([string]$Folders.GameDir, (Get-GameExeName))
    if (-not [IO.File]::Exists($gameExe)) { $problems.Add("The game is missing: $gameExe. Set the game folder in Settings.") }
    if ([string]$Folders.CacheDir -eq "") { $problems.Add("The cache folder is not set.") }
    foreach ($p in @(Get-SettingsProblems $Settings)) { $problems.Add($p) }
    foreach ($path in @($exe, [string]$Folders.GameDir, [string]$Folders.CacheDir)) {
        if ($path -ne "" -and -not (Test-CmdSafePath $path)) { $problems.Add("A path has a % in it, which a console command line cannot hold: $path") }
    }
    $problems.ToArray()
}

function Start-Preload($Settings, $Folders, $HashCache = $null) {
    # Checks first (containment and machine locks exactly as Launch), then takes rebar.lock and
    # starts the selected build with REBAR_PRELOAD=1 in a visible console, with a run's
    # environment and command line. Returns the state Update-Preload follows; Problems is
    # non-empty when nothing started.
    $ownLock = (Get-RebarPaths $Folders).OwnLock
    $state = @{ Problems = @(); Process = $null; Exe = [string]$Settings.Exe; Sha256 = ""; MarkerPath = (Get-PreloadMarkerPath $Folders); StatusPath = (Get-PreloadStatusPath $Folders); Done = $null; LockPath = $ownLock; LockLine = "" }
    $containment = $null
    if ($state.Exe -ne "" -and [IO.File]::Exists($state.Exe)) { $containment = Get-ContainmentState $state.Exe }
    $running = @(Get-RunningRuntimeProcesses).Count -gt 0
    $held = @(Get-HeldLocks $ownLock @($Settings.LockFiles))
    $problems = @(Get-PreloadProblems $Settings $Folders $containment $running $held)
    if ($problems.Count -gt 0) { $state.Problems = $problems; return $state }
    try { $state.LockLine = Enter-OwnLock $ownLock "preload" }
    catch { $state.Problems = @("Not preloading: $($_.Exception.Message)"); return $state }
    try {
        $state.Sha256 = Get-FileSha256 $state.Exe $HashCache
        [void][IO.Directory]::CreateDirectory([string]$Folders.CacheDir)
        if ([IO.File]::Exists($state.StatusPath)) { [IO.File]::Delete($state.StatusPath) }
        $command = Get-PreloadCommandLine $state.Exe (Get-GameArguments $Settings $Folders) $state.StatusPath
        $runEnv = Get-GameEnvironment $Settings $Folders
        $runEnv["REBAR_PRELOAD"] = "1"
        $state.Process = Start-RebarConsole (Get-RunWorkingDir $Settings $Folders) $command $runEnv
    } catch {
        $state.Problems = @("Could not start the preload: $($_.Exception.Message)")
        [void](Exit-OwnLock $state.LockPath $state.LockLine); $state.LockLine = ""
    }
    $state
}

function Update-Preload($State) {
    # Moves the steps the console reported into the marker (for the build's SHA-256) and returns
    # Running (the console window is still open) and Done (Get-PreloadDone). Call it on a timer
    # while Running, and once more after. Once the console has closed, rebar.lock is let go.
    if ([IO.File]::Exists($State.StatusPath)) {
        $lines = @([IO.File]::ReadAllLines($State.StatusPath) | ForEach-Object { $_.Trim() })
        $marker = Read-PreloadMarker $State.MarkerPath
        $now = Get-PreloadDone $marker $State.Sha256
        foreach ($step in Get-PreloadSteps) {
            if ($lines -contains $step -and -not $now.$step) { Write-PreloadStep $State.MarkerPath $step $State.Sha256 }
        }
    }
    $running = $null -ne $State.Process -and -not $State.Process.HasExited
    if (-not $running -and $State.ContainsKey("LockLine") -and $State.LockLine -ne "") { [void](Exit-OwnLock $State.LockPath $State.LockLine); $State.LockLine = "" }
    $State.Done = Get-PreloadDone (Read-PreloadMarker $State.MarkerPath) $State.Sha256
    [pscustomobject]@{ Running = $running; Done = $State.Done }
}

# ---------------------------------------------------------------- background shader warm-up runner

function Get-RunWorkingDir($Settings, $Folders) {
    # Where a run starts: the runtime folder when it is there (the larp .bat files pushd into it), else the exe's folder.
    if ([IO.Directory]::Exists([string]$Folders.Root)) { return [string]$Folders.Root }
    [IO.Path]::GetDirectoryName([string]$Settings.Exe)
}

function Get-WarmupStepArguments([string]$Step, [string]$ArgumentsText) {
    # The one warm-up step is a normal run command line; REBAR_PRELOAD=1 (in its environment) makes it a preload.
    if ($Step -ceq "pipelines") { return $ArgumentsText }
    throw "Unknown warm-up step '$Step'."
}

function Get-WarmupProgressFromLine([string]$Line) {
    # Parses progress lines from the preload run's log (stderr).
    if ([string]::IsNullOrEmpty($Line)) { return $null }
    $plain = ($Line -replace "$([char]27)\[[0-9;]*m", "").Trim()
    if ($plain -eq "") { return $null }
    if ($plain -match '(\d+)\s+of\s+(\d+)') {
        return [pscustomobject]@{ Kind = "pipelines"; Done = [int]$Matches[1]; Total = [int]$Matches[2]; Text = $plain }
    }
    if ($plain -match '(\d+)\s+pipelines known.*?(\d+)\s+to make') {
        return [pscustomobject]@{ Kind = "pipelines-init"; Done = 0; Total = [int]$Matches[2]; Text = $plain }
    }
    if ($plain -match '(\d+)\s+shaders in the cache') {
        return [pscustomobject]@{ Kind = "shaders"; Done = [int]$Matches[1]; Total = 0; Text = $plain }
    }
    [pscustomobject]@{ Kind = "line"; Done = 0; Total = 0; Text = $plain }
}

function Start-WarmupStep([string]$Exe, [string]$Step, [string]$ArgumentsText, $Environment, [string]$WorkingDir = "") {
    # Runs the warm-up step ("pipelines": a run with REBAR_PRELOAD=1) with CreateNoWindow and clean
    # REBAR_* isolation, draining the log (stderr; stdout is only drained) to a shared temp file so
    # the UI timer can parse progress safely on PS 5.1.
    $stepArgs = Get-WarmupStepArguments $Step $ArgumentsText
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = $stepArgs
    $psi.WorkingDirectory = [IO.Path]::GetDirectoryName($Exe)
    if ($WorkingDir -ne "" -and [IO.Directory]::Exists($WorkingDir)) { $psi.WorkingDirectory = $WorkingDir }
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    foreach ($k in @($psi.EnvironmentVariables.Keys)) { if ($k -like "REBAR_*") { $psi.EnvironmentVariables.Remove($k) } }
    if ($null -ne $Environment) {
        foreach ($k in $Environment.Keys) { $psi.EnvironmentVariables[[string]$k] = [string]$Environment[$k] }
    }
    $outPath = [IO.Path]::Combine([IO.Path]::GetTempPath(), "rebar-warmup-$Step-$([guid]::NewGuid().ToString('N').Substring(0,8)).log")
    # The tracing log goes to stderr, so the file takes stderr; stdout is drained into nothing.
    $errFile = New-Object System.IO.FileStream $outPath, ([IO.FileMode]::Create), ([IO.FileAccess]::Write), ([IO.FileShare]::ReadWrite), 1
    $outFile = [IO.Stream]::Null
    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi
    try { [void]$p.Start() } catch {
        $errFile.Dispose()
        if ([IO.File]::Exists($outPath)) { try { [IO.File]::Delete($outPath) } catch { } }
        throw
    }
    @{
        Step = $Step; Process = $p; OutPath = $outPath; OutFile = $outFile; ErrFile = $errFile
        OutCopy = $p.StandardOutput.BaseStream.CopyToAsync($outFile)
        ErrCopy = $p.StandardError.BaseStream.CopyToAsync($errFile)
        WorkingDir = $WorkingDir
        ReadPos = [long]0; Remainder = ""
    }
}

function Read-WarmupStepLines($StepRun, [switch]$Flush) {
    # Reads newly appended log lines from $StepRun's log file since the last poll.
    $lines = New-Object System.Collections.Generic.List[string]
    if ($null -eq $StepRun -or -not [IO.File]::Exists($StepRun.OutPath)) { return @() }
    $fs = [IO.File]::Open($StepRun.OutPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        if ($fs.Length -gt $StepRun.ReadPos) {
            [void]$fs.Seek($StepRun.ReadPos, [IO.SeekOrigin]::Begin)
            $count = [int][Math]::Min(($fs.Length - $StepRun.ReadPos), 262144)
            $buf = New-Object byte[] $count
            $got = $fs.Read($buf, 0, $count)
            $StepRun.ReadPos += $got
            $chunk = $StepRun.Remainder + [Text.Encoding]::UTF8.GetString($buf, 0, $got)
            $parts = $chunk -split "`r?`n"
            for ($i = 0; $i -lt ($parts.Length - 1); $i++) { $lines.Add($parts[$i]) }
            $StepRun.Remainder = $parts[$parts.Length - 1]
        }
    } finally { $fs.Dispose() }
    if ($Flush -and $StepRun.Remainder -ne "") {
        $lines.Add($StepRun.Remainder)
        $StepRun.Remainder = ""
    }
    $lines.ToArray()
}

function Close-WarmupStep($StepRun) {
    if ($null -eq $StepRun) { return }
    try { [void]$StepRun.OutCopy.Wait(3000) } catch { }
    try { [void]$StepRun.ErrCopy.Wait(3000) } catch { }
    try { $StepRun.OutFile.Dispose() } catch { }
    try { $StepRun.ErrFile.Dispose() } catch { }
    try { $StepRun.Process.Dispose() } catch { }
    if ([IO.File]::Exists($StepRun.OutPath)) { try { [IO.File]::Delete($StepRun.OutPath) } catch { } }
}

function Start-WarmupSession($Settings, $Folders, $HashCache = $null) {
    # Starts the in-window warm-up (one "pipelines" step: a run with REBAR_PRELOAD=1) after checking
    # containment, locks, game folder and cache folder. Holds rebar.lock until finished/cancelled.
    $ownLock = (Get-RebarPaths $Folders).OwnLock
    $session = @{
        Problems = @(); Steps = @(Get-PreloadSteps); StepIndex = 0; StepRun = $null
        Exe = [string]$Settings.Exe; Sha256 = ""; GameDir = [string]$Folders.GameDir; Arguments = ""; WorkDir = ""
        Env = $null; MarkerPath = (Get-PreloadMarkerPath $Folders)
        LockPath = $ownLock; LockLine = ""; Clock = $null; LastProgress = $null
        Completed = $false; Succeeded = $false; Cancelled = $false; Error = ""
    }
    $containment = $null
    if ($session.Exe -ne "" -and [IO.File]::Exists($session.Exe)) { $containment = Get-ContainmentState $session.Exe }
    $running = @(Get-RunningRuntimeProcesses).Count -gt 0
    $held = @(Get-HeldLocks $ownLock @($Settings.LockFiles))
    $problems = @(Get-PreloadProblems $Settings $Folders $containment $running $held)
    if ($problems.Count -gt 0) { $session.Problems = $problems; return $session }
    try { $session.LockLine = Enter-OwnLock $ownLock "preload" }
    catch { $session.Problems = @("Not preloading: $($_.Exception.Message)"); return $session }
    try {
        $session.Sha256 = Get-FileSha256 $session.Exe $HashCache
        [void][IO.Directory]::CreateDirectory([string]$Folders.CacheDir)
        $session.Env = Get-GameEnvironment $Settings $Folders
        $session.Env["REBAR_PRELOAD"] = "1"
        $session.Env["REBAR_LOG"] = "info"   # the progress lines are info
        $session.Arguments = Get-GameArguments $Settings $Folders
        $session.WorkDir = Get-RunWorkingDir $Settings $Folders
        $session.Clock = [Diagnostics.Stopwatch]::StartNew()
        $session.StepRun = Start-WarmupStep $session.Exe $session.Steps[0] $session.Arguments $session.Env $session.WorkDir
    } catch {
        $session.Problems = @("Could not start shader warm-up: $($_.Exception.Message)")
        [void](Exit-OwnLock $session.LockPath $session.LockLine); $session.LockLine = ""
    }
    $session
}

function Update-WarmupSession($Session) {
    # Polls active warm-up step, parses stdout progress lines, records the completed step in the
    # preload marker and releases rebar.lock when done.
    if ($null -eq $Session -or $Session.Completed -or $null -eq $Session.StepRun) { return }
    $sr = $Session.StepRun
    foreach ($line in @(Read-WarmupStepLines $sr)) {
        $prog = Get-WarmupProgressFromLine $line
        if ($null -ne $prog) { $Session.LastProgress = $prog }
    }
    if (-not $sr.Process.HasExited) { return }

    $exitCode = $sr.Process.ExitCode
    try { [void]$sr.OutCopy.Wait(3000) } catch { }
    foreach ($line in @(Read-WarmupStepLines $sr -Flush)) {
        $prog = Get-WarmupProgressFromLine $line
        if ($null -ne $prog) { $Session.LastProgress = $prog }
    }
    Close-WarmupStep $sr
    $Session.StepRun = $null
    $stepName = $Session.Steps[$Session.StepIndex]

    if ($exitCode -ne 0) {
        $Session.Completed = $true; $Session.Succeeded = $false
        $Session.Error = "$stepName exited with code $exitCode."
        if ($Session.LockLine -ne "") { [void](Exit-OwnLock $Session.LockPath $Session.LockLine); $Session.LockLine = "" }
        return
    }

    Write-PreloadStep $Session.MarkerPath $stepName $Session.Sha256
    if ($Session.StepIndex + 1 -lt $Session.Steps.Count) {
        $Session.StepIndex++
        $Session.LastProgress = $null
        try {
            $Session.StepRun = Start-WarmupStep $Session.Exe $Session.Steps[$Session.StepIndex] $Session.Arguments $Session.Env $Session.WorkDir
        } catch {
            $Session.Completed = $true; $Session.Succeeded = $false
            $Session.Error = "Could not start $($Session.Steps[$Session.StepIndex]): $($_.Exception.Message)"
            if ($Session.LockLine -ne "") { [void](Exit-OwnLock $Session.LockPath $Session.LockLine); $Session.LockLine = "" }
        }
        return
    }

    $Session.Completed = $true; $Session.Succeeded = $true
    if ($Session.LockLine -ne "") { [void](Exit-OwnLock $Session.LockPath $Session.LockLine); $Session.LockLine = "" }
}

function Stop-WarmupSession($Session) {
    # Cancels an active warm-up session, killing the full process tree (including child warm
    # worker processes) and releasing rebar.lock.
    if ($null -eq $Session) { return }
    $Session.Cancelled = $true
    $Session.Completed = $true
    $Session.Succeeded = $false
    if ($null -ne $Session.StepRun) {
        $p = $Session.StepRun.Process
        try {
            if ($null -ne $p -and -not $p.HasExited) { [void](Invoke-TaskKillTree $p.Id) }
        } catch { }
        Close-WarmupStep $Session.StepRun
        $Session.StepRun = $null
    }
    if ($Session.ContainsKey("LockLine") -and $Session.LockLine -ne "") {
        [void](Exit-OwnLock $Session.LockPath $Session.LockLine)
        $Session.LockLine = ""
    }
}
