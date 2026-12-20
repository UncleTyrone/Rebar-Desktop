# lib/Run.ps1: the UI-free run engine. Start-Run checks and starts a game and returns a state
# object; Update-Run (once a second) follows relaunches, tracks memory and applies the memory
# guard; Stop-Run ends the whole process tree; Complete-Run writes result.json (when run logs are
# kept) and never throws. With KeepLogs off nothing about the run is written to disk: no run
# folder, logs, evidence or result.json; the game's output is held in memory, and Open-RunLogs
# writes it out when run logs are switched on during the run. The UI only renders the state.
# Functions only.

function Format-Elapsed([TimeSpan]$Span) {
    "{0}:{1:D2}:{2:D2}" -f [int][Math]::Floor($Span.TotalHours), $Span.Minutes, $Span.Seconds
}

function Get-FpsFromLogText([string]$Text) {
    # The last fps / ms/frame figure in a piece of game.log or play.log, or "".
    # Accepts "19.6 fps, 51.0 ms/frame" and the looser "19.6 fps" / "51.0 ms/frame" forms.
    # When the log has a present-interval report ("times between presents over N frames: ... total
    # interval U us") its figures win: they span the whole reporting window, where the fps line
    # covers only the last second.
    $plain = $Text -replace "$([char]27)\[[0-9;]*m", ""
    $window = [regex]::Matches($plain, "times between presents over (\d+) frames:.*?total interval (\d+) us")
    if ($window.Count -gt 0) {
        $w = $window[$window.Count - 1]
        $frames = [double]$w.Groups[1].Value; $us = [double]$w.Groups[2].Value
        if ($frames -gt 0 -and $us -gt 0) {
            $ci = [Globalization.CultureInfo]::InvariantCulture
            return ("{0} fps, {1} ms/frame" -f ($frames * 1e6 / $us).ToString("0.0", $ci), ($us / ($frames * 1000)).ToString("0.0", $ci))
        }
    }
    $found = [regex]::Matches($plain, "([0-9.]+)\s*fps(?:,\s*([0-9.]+)\s*ms/frame)?", [Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($found.Count -eq 0) { return "" }
    $last = $found[$found.Count - 1]
    $fps = $last.Groups[1].Value
    if ($last.Groups[2].Success) { return "$fps fps, $($last.Groups[2].Value) ms/frame" }
    "$fps fps, 0 ms/frame"
}

function Get-RunExitDiagnosis($ExitCode, [string]$LogTail = "") {
    # What a failed end most likely means and what to try, from the exit code and the end of the
    # game's log; "" for a clean exit or a code nothing is known about. The first line of the text
    # names the code; the log tail decides between causes that share one.
    if ($null -eq $ExitCode -or [int]$ExitCode -eq 0) { return "" }
    $code = [int]$ExitCode
    # Windows codes are 32-bit patterns: PowerShell reads the literal 0xC0000005 as the int -1073741819, as .NET gives it.
    $h = "0x{0:X8}" -f $code
    $lower = $LogTail.ToLowerInvariant()
    if ($code -ge 0x887A0005 -and $code -le 0x887A0007) {
        return "GPU failure ($h): the driver reset or the device was removed. Update the graphics driver, use Series S on an 8 GB card, close overlays, and turn on GPU crash details (Play > During play) before the next run."
    }
    if ($lower.Contains("os error 1455") -or $lower.Contains("paging file is too small") -or $lower.Contains("commit limit")) {
        return "Windows ran out of virtual memory (os error 1455): the commit limit was exhausted. Set the pagefile to System Managed in PC Setup (with 20+ GB free on its drive), close heavy apps and restart Windows."
    }
    if ($lower.Contains("llvm error: out of memory")) {
        return "A shader compile ran out of memory ($h). Close heavy apps and check the Windows pagefile in PC Setup."
    }
    if (($code -eq 101 -or $code -eq 0xC0000409) -and -not $lower.Contains("unhandled exception ") -and
        ($lower.Contains("host gpu failure") -or $lower.Contains("device removed") -or $lower -match '0x887a000[567]')) {
        return "Stopped after a reported GPU failure (exit $h). Look at game.log for the device error; update the graphics driver."
    }
    switch ($code) {
        0xC000001D { return "Illegal instruction ($h): this CPU lacks instructions rebar.exe was built for (x86-64-v3, AVX2). See the CPU line in PC Setup and include the CPU model with any report." }
        0xC0000005 {
            if ($lower.Contains("amdxc64.dll")) { return "Crash in the AMD shader compiler ($h): update the Radeon driver and try Series S." }
            if ($lower.Contains("nvwgf2umx.dll") -or $lower.Contains("sl.interposer.dll")) { return "Crash in the NVIDIA / frame generation driver ($h): turn frame generation off, update the NVIDIA driver." }
            return "Access violation ($h): check the pagefile is System Managed (PC Setup), run Hash Check on the game files, and see crashes.log in the data folder."
        }
        0xC0000409 { return "Stopped unexpectedly ($h). The code alone does not name a cause: see the last error in game.log (Logs page)." }
        0x80000003 { return "Game assertion / breakpoint ($h): a game file may be missing or damaged. Run Hash Check; crashes.log in the data folder has the offset." }
        0xE06D7363 {
            if ($lower -match '887a000[567]') { return "An unhandled error ($h) after a GPU driver reset: update the graphics driver, use Series S on 8 GB cards, close browsers and overlays." }
            if ($lower.Contains("8007000e") -or $lower.Contains("bad_alloc") -or $lower.Contains("out of memory")) { return "An unhandled error ($h): Windows ran out of memory. Set the pagefile to System Managed and close other heavy apps." }
            if ($lower.Contains("sl.") -or $lower.Contains("nvngx")) { return "An unhandled error ($h) from DLSS / frame generation: turn frame generation off and update the NVIDIA driver." }
            return "An unhandled error the game or a graphics component did not handle ($h). Update the GPU driver, try with frame generation off, and send game.log if it repeats."
        }
    }
    if ($code -eq 78) { return "Unsupported GPU (exit 78): the game needs DirectX 12 hardware ray tracing (RTX 20 series / RX 6000 series or newer)." }
    ""
}

function Get-ShownFpsFromLogText([string]$Text) {
    # While frame generation runs, the pictures shown a second and the generator: "78.0 DLSS 3x"
    # from the last frame generation line (rebar_gpu::dlssfg's, given with the frame line), or ""
    # when there is none or it says frame generation is off.
    $plain = $Text -replace "$([char]27)\[[0-9;]*m", ""
    $found = [regex]::Matches($plain, "frame generation (off|\S+ \d+x): per second [0-9.]+ frames generated by DLSS and [0-9.]+ by FSR, ([0-9.]+) presented by it")
    if ($found.Count -eq 0) { return "" }
    $last = $found[$found.Count - 1]
    if ($last.Groups[1].Value -eq "off") { return "" }
    "$($last.Groups[2].Value) $($last.Groups[1].Value)"
}

function Read-LogTail([string]$Path) {
    # The last 64 KB of a log another process is still writing, or "".
    if (-not [IO.File]::Exists($Path)) { return "" }
    $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $n = [int][Math]::Min($fs.Length, 65536)
        [void]$fs.Seek(-$n, [IO.SeekOrigin]::End)
        $buf = New-Object byte[] $n
        $read = $fs.Read($buf, 0, $n)
        [Text.Encoding]::UTF8.GetString($buf, 0, $read)
    } finally { $fs.Dispose() }
}

# ---------------------------------------------------------------- processes

function Add-LogSinkType {
    # RebarLogSink: where a stream the launcher drains goes while run logs are off. It holds the
    # newest bytes in memory (at most $Limit; older ones are counted and let go), so nothing is
    # written to disk, and Attach hands what it holds to a file and writes on into it from then on:
    # run logs switched on while the game runs keep the game's output from its start.
    if ($null -ne ('RebarLogSink' -as [type])) { return }
    Add-Type -TypeDefinition @"
using System;
using System.IO;
public sealed class RebarLogSink : Stream {
    readonly object gate = new object();
    readonly long limit;
    MemoryStream held = new MemoryStream();
    Stream file;
    long dropped;
    public RebarLogSink(long limit) { this.limit = limit < 4096 ? 4096 : limit; }
    public bool Attached { get { lock (gate) { return file != null; } } }
    public long Dropped { get { lock (gate) { return dropped; } } }
    public long Held { get { lock (gate) { return held == null ? 0 : held.Length; } } }
    public void Attach(Stream target) {
        lock (gate) {
            if (file != null) { throw new InvalidOperationException("already attached"); }
            if (dropped > 0) {
                byte[] note = System.Text.Encoding.UTF8.GetBytes("[launcher: run logs were switched on during the run; the first " + dropped + " bytes the game wrote were not kept]\n");
                target.Write(note, 0, note.Length);
            }
            held.WriteTo(target);
            target.Flush();
            held = null;
            file = target;
        }
    }
    public override void Write(byte[] buffer, int offset, int count) {
        lock (gate) {
            if (file != null) { file.Write(buffer, offset, count); return; }
            if (held == null) { return; }
            held.Write(buffer, offset, count);
            if (held.Length > limit) {
                // Keep the newest half: one copy each time half the limit has come in.
                long keep = limit / 2;
                long drop = held.Length - keep;
                MemoryStream next = new MemoryStream();
                next.Write(held.GetBuffer(), (int)drop, (int)keep);
                held = next;
                dropped += drop;
            }
        }
    }
    public override void Flush() { lock (gate) { if (file != null) { file.Flush(); } } }
    public override bool CanRead { get { return false; } }
    public override bool CanSeek { get { return false; } }
    public override bool CanWrite { get { return true; } }
    public override long Length { get { throw new NotSupportedException(); } }
    public override long Position { get { throw new NotSupportedException(); } set { throw new NotSupportedException(); } }
    public override int Read(byte[] buffer, int offset, int count) { throw new NotSupportedException(); }
    public override long Seek(long offset, SeekOrigin origin) { throw new NotSupportedException(); }
    public override void SetLength(long value) { throw new NotSupportedException(); }
    protected override void Dispose(bool disposing) {
        if (disposing) { lock (gate) { if (file != null) { file.Dispose(); file = null; } held = null; } }
        base.Dispose(disposing);
    }
}
"@
}

function New-LogFileStream([string]$Path) {
    # Unbuffered (size 1) and shared, so the status line can read game.log while it grows.
    New-Object System.IO.FileStream $Path, ([IO.FileMode]::Create), ([IO.FileAccess]::Write), ([IO.FileShare]::ReadWrite), 1
}

function Start-LoggedProcess([string]$Exe, [string]$Arguments, $Environment, [string]$ErrPath, [string]$OutPath, [string]$WorkingDirectory = "") {
    # Starts $Exe in its own folder with $Environment set for that child only (every REBAR_* the
    # launcher itself has is dropped), stderr and stdout copied to files as they come. An empty
    # path drains that stream into a RebarLogSink in memory instead (the pipe must always be
    # read, or the game blocks once its buffer is full), which Open-RunLogs can later hand to a
    # file. Close-LoggedProcess after it exits.
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = $Arguments
    # The working folder is the runtime folder (as the larp .bat files pushd into it) when given and there, else the exe's own folder.
    $psi.WorkingDirectory = [IO.Path]::GetDirectoryName($Exe)
    if ($WorkingDirectory -ne "" -and [IO.Directory]::Exists($WorkingDirectory)) { $psi.WorkingDirectory = $WorkingDirectory }
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardError = $true; $psi.RedirectStandardOutput = $true
    foreach ($k in @($psi.EnvironmentVariables.Keys)) { if ($k -like "REBAR_*") { $psi.EnvironmentVariables.Remove($k) } }
    foreach ($k in $Environment.Keys) { $psi.EnvironmentVariables[$k] = $Environment[$k] }
    Add-LogSinkType
    if ($ErrPath -ne "") { $errFile = New-LogFileStream $ErrPath } else { $errFile = New-Object RebarLogSink (32MB) }
    if ($OutPath -ne "") { $outFile = New-LogFileStream $OutPath } else { $outFile = New-Object RebarLogSink (4MB) }
    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi
    try { [void]$p.Start() } catch { $errFile.Dispose(); $outFile.Dispose(); throw }
    @{
        Process = $p; ErrFile = $errFile; OutFile = $outFile
        ErrCopy = $p.StandardError.BaseStream.CopyToAsync($errFile)
        OutCopy = $p.StandardOutput.BaseStream.CopyToAsync($outFile)
    }
}

function Close-LoggedProcess($Logged) {
    try { [void]$Logged.ErrCopy.Wait(5000); [void]$Logged.OutCopy.Wait(5000) }
    finally { $Logged.ErrFile.Dispose(); $Logged.OutFile.Dispose() }
}

function Get-RelaunchedProcess([int]$ParentId, [string]$Name, [datetime]$NotBefore) {
    # The title's XLaunchNewGame makes rebar.exe start a new rebar.exe (its child, same exe)
    # and then exit. Returns that child, or $null. The start time check keeps a reused parent pid
    # from matching an unrelated process.
    $found = @(Get-CimInstance -ClassName Win32_Process -Filter "Name = '$Name' AND ParentProcessId = $ParentId" -ErrorAction SilentlyContinue)
    foreach ($c in $found) {
        $p = Get-Process -Id $c.ProcessId -ErrorAction SilentlyContinue
        if ($null -eq $p) { continue }
        try { if ($p.StartTime -ge $NotBefore) { return $p } } catch [System.ComponentModel.Win32Exception] { }
    }
    $null
}

function Invoke-TaskKillTree([int]$ProcessId) {
    # taskkill /T /F: the process and every process it started. Returns taskkill's exit code
    # (0 done, 128 no such process). Run through ProcessStartInfo, not &, because PowerShell 5.1
    # turns a native program's stderr into a terminating error under ErrorAction Stop.
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = [IO.Path]::Combine($env:SystemRoot, "System32\taskkill.exe")
    $psi.Arguments = "/T /F /PID $ProcessId"
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardError = $true; $psi.RedirectStandardOutput = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    try {
        $err = $p.StandardError.ReadToEndAsync()
        [void]$p.StandardOutput.ReadToEnd()
        [void]$err.Wait(15000)
        if (-not $p.WaitForExit(15000)) { return -1 }
        $p.ExitCode
    } finally { $p.Dispose() }
}

# ---------------------------------------------------------------- evidence (background runspace)

function Add-ScreenSizeType {
    # powershell.exe is not DPI-aware, so at 125% scaling WinForms' Screen.Bounds is the scaled
    # size (2752x1152 on a 3440x1440 screen) while CopyFromScreen copies physical pixels: shots
    # sized from Bounds lose the right and bottom of the screen. The screen DC's DESKTOPHORZRES/
    # DESKTOPVERTRES are the physical size. Types are shared by the whole process, so the evidence
    # runspace can use it once this has run.
    if ($null -ne ('RebarScreen' -as [type])) { return }
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class RebarScreen {
    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr hwnd);
    [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr hwnd, IntPtr hdc);
    [DllImport("gdi32.dll")] static extern int GetDeviceCaps(IntPtr hdc, int index);
    // Width and height of the primary screen in physical pixels; 0, 0 when there is no screen.
    public static int[] PhysicalSize() {
        IntPtr dc = GetDC(IntPtr.Zero);
        if (dc == IntPtr.Zero) { return new int[] { 0, 0 }; }
        try { return new int[] { GetDeviceCaps(dc, 118), GetDeviceCaps(dc, 117) }; }
        finally { ReleaseDC(IntPtr.Zero, dc); }
    }
}
"@
}

function Get-EvidenceScript {
    # Runs on its own thread so full-size screenshots never freeze the window: mem.tsv every
    # second, a screenshot every $ShotEvery seconds. Stops when $Shared.Stop is set (Complete-Run).
    # It follows $Shared.GamePid, which moves on when the title relaunches itself.
    {
        param([string]$RunDir, [int]$ShotEvery, $Shared)
        Add-Type -AssemblyName System.Windows.Forms, System.Drawing, Microsoft.VisualBasic
        $info = New-Object Microsoft.VisualBasic.Devices.ComputerInfo
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $shots = [IO.Path]::Combine($RunDir, "shots")
        $mem = [IO.Path]::Combine($RunDir, "mem.tsv")
        $errors = [IO.Path]::Combine($RunDir, "evidence-errors.txt")
        [void][IO.Directory]::CreateDirectory($shots)
        [IO.File]::WriteAllText($mem, "t`tworking_gb`tprivate_gb`tavail_gb`r`n")
        $nextShot = 0
        while (-not $Shared.Stop) {
            $tick = $sw.ElapsedMilliseconds
            $t = [int]($tick / 1000)
            $p = Get-Process -Id $Shared.GamePid -ErrorAction SilentlyContinue
            if ($null -ne $p) {   # none for a moment while the title relaunches itself
                try {
                    [IO.File]::AppendAllText($mem, ("{0}`t{1:N2}`t{2:N2}`t{3:N2}`r`n" -f $t, ($p.WorkingSet64 / 1GB), ($p.PrivateMemorySize64 / 1GB), ($info.AvailablePhysicalMemory / 1GB)))
                    if ($ShotEvery -gt 0 -and $t -ge $nextShot) {
                        $nextShot = $t + $ShotEvery
                        $size = [RebarScreen]::PhysicalSize()
                        if ($size[0] -le 0 -or $size[1] -le 0) { $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds; $size = @($b.Width, $b.Height) }
                        $bmp = New-Object System.Drawing.Bitmap $size[0], $size[1]
                        $g = [System.Drawing.Graphics]::FromImage($bmp)
                        try {
                            # The primary screen's top left is 0,0 in physical and in scaled pixels alike.
                            $g.CopyFromScreen([System.Drawing.Point]::Empty, [System.Drawing.Point]::Empty, (New-Object System.Drawing.Size $size[0], $size[1]))
                            $bmp.Save([IO.Path]::Combine($shots, ("shot-{0:D4}.png" -f $t)), [System.Drawing.Imaging.ImageFormat]::Png)
                        } finally { $g.Dispose(); $bmp.Dispose() }
                    }
                } catch {
                    [IO.File]::AppendAllText($errors, ("{0}`t{1}`r`n" -f $t, $_.Exception.Message))
                }
            }
            while (-not $Shared.Stop -and ($sw.ElapsedMilliseconds - $tick) -lt 1000) { Start-Sleep -Milliseconds 100 }
        }
    }
}

function Start-Evidence([string]$RunDir, [int]$ShotEvery, [int]$GamePid) {
    Add-ScreenSizeType
    $shared = [hashtable]::Synchronized(@{ Stop = $false; GamePid = $GamePid })
    $ps = [powershell]::Create()
    [void]$ps.AddScript((Get-EvidenceScript)).AddArgument($RunDir).AddArgument($ShotEvery).AddArgument($shared)
    @{ Shell = $ps; Shared = $shared; Handle = $ps.BeginInvoke() }
}

function Stop-Evidence($Evidence) {
    $Evidence.Shared.Stop = $true
    try {
        if ($Evidence.Handle.AsyncWaitHandle.WaitOne(10000)) { [void]$Evidence.Shell.EndInvoke($Evidence.Handle) } else { $Evidence.Shell.Stop() }
    } finally { $Evidence.Shell.Dispose() }
}

# ---------------------------------------------------------------- the run

function New-RunState($Settings, $Folders) {
    # A run that has not started. Start-Run fills it; the UI reads it.
    @{
        Started = $false; Completed = $false; Problems = @(); Notes = @(); Errors = (New-Object System.Collections.Generic.List[string])
        Settings = $Settings; Folders = $Folders; Exe = [string]$Settings.Exe; ExeSha = ""; ExeName = ""
        Process = $null; Logged = $null; Evidence = $null; Dir = ""; Name = ""; LastLog = ""
        Clock = $null; StartTime = [datetime]::MinValue; Relaunches = 0; StopReason = "exited"; ExitCode = $null
        PrivateGB = 0.0; AvailableGB = 0.0; PeakPrivate = 0.0; MinAvailable = 999.0; Fps = ""; ShownFps = ""; Diagnosis = ""
        PresetModified = (Test-PresetModified $Settings); Memory = $null; ResultPath = ""
        LockPath = ""; LockLine = ""; Backup = ""; Arguments = ""; Environment = $null
    }
}

function Get-LaunchCheck($Settings, $Folders) {
    # Every launch check, in order. Returns Problems (sentences, empty when it may start) and the
    # build's Containment state (or $null when the build is missing). Changes nothing.
    $problems = New-Object System.Collections.Generic.List[string]
    foreach ($p in @(Get-SettingsProblems $Settings)) { $problems.Add($p) }
    foreach ($p in @(Get-FolderProblems $Folders)) { $problems.Add($p) }
    if (@(Get-RunningRuntimeProcesses).Count -gt 0) { $problems.Add("Another rebar.exe is already running (a test run or an earlier game). Wait for it to end, then launch.") }
    $paths = Get-RebarPaths $Folders
    # Another job on this PC (the team's PR tester, another Rebar window) holds a lock.
    foreach ($p in @(Get-LockProblems @(Get-HeldLocks $paths.OwnLock @($Settings.LockFiles)) "launch")) { $problems.Add($p) }
    if (-not [IO.File]::Exists($paths.GameExe)) { $problems.Add("The game is missing: $($paths.GameExe). Set the game folder in Settings.") }
    $containment = $null
    $exe = [string]$Settings.Exe
    if ($exe -eq "" -or -not [IO.File]::Exists($exe)) { $problems.Add("Pick a build: no rebar.exe is selected (put rebar.exe in <Rebar folder>\bin, or compile one in Build & Tools if you only have source).") }
    elseif ([string]::Equals([IO.Path]::GetFileName($exe), (Get-GameExeName), [StringComparison]::OrdinalIgnoreCase)) {
        $problems.Add("Wrong exe selected: game_scarlett_master.exe belongs in Settings -> Game folder. Pick rebar.exe as the Build.")
    }
    else {
        $containment = Get-ContainmentState $exe
        $bypass = $Settings.Contains("ContainmentBypass") -and [bool]$Settings.ContainmentBypass
        if (-not $containment.Contained -and -not $bypass) {
            $problems.Add("Not launching: this build is not cut off from the network ($((Get-ContainmentProblems $containment) -join ', ')). Press Block network (admin), then check again.")
        }
    }
    if ($Settings.SaveChoice -eq "reset") {
        $target = Get-ConvertedSaveTarget $Folders.DataDir (Get-TitleId $Folders.GameDir)
        $source = $paths.ConvertedSaveDir
        if ($target -eq "") { $problems.Add("No title id in the game's MicrosoftGame.config, so the save folder is unknown. Pick 'Keep current saves'.") }
        elseif (-not [IO.Directory]::Exists($source) -or @([IO.Directory]::GetDirectories($source, "SARC*")).Count -eq 0) {
            $problems.Add("No converted save (a SARC* folder) in $source. Put yours there, or pick 'Keep current saves'.")
        }
    }
    [pscustomobject]@{ Problems = $problems.ToArray(); Containment = $containment }
}

function Start-Run($Settings, $Folders, $HashCache = $null) {
    # Checks everything first and changes nothing when a check fails (State.Problems says why).
    # Only then: rebar.lock, the save backup, the DPI override, the converted-save reset, the run
    # folder (KeepLogs only) and the start. A failed backup stops the launch before anything else changes.
    $state = New-RunState $Settings $Folders
    $check = Get-LaunchCheck $Settings $Folders
    if ($check.Problems.Count -gt 0) { $state.Problems = $check.Problems; return $state }
    $exe = [string]$Settings.Exe
    $paths = Get-RebarPaths $Folders
    $notes = New-Object System.Collections.Generic.List[string]
    if ($Settings.Contains("ContainmentBypass") -and [bool]$Settings.ContainmentBypass -and ($null -eq $check.Containment -or -not $check.Containment.Contained)) {
        $notes.Add("containment bypass (dev)")
    }
    try { $state.LockLine = Enter-OwnLock $paths.OwnLock "run"; $state.LockPath = $paths.OwnLock }
    catch { $state.Problems = @("Not launching: $($_.Exception.Message)"); return $state }
    try {
        # No run folder with KeepLogs off; the backup's manifest then names no run ("").
        $runDir = ""
        if ($Settings.KeepLogs) { $runDir = Get-FreeRunDir (Get-RunsDir $Folders $Settings) }
        try { $backup = Invoke-LaunchBackup $Settings $Folders ([IO.Path]::GetFileName($runDir)) }
        catch { throw "$($_.Exception.Message) Your saves are untouched. To launch without a backup, turn off Save backups in Settings." }
        $state.Backup = $backup.Record
        $notes.Add($backup.Note)
        if ($null -ne $check.Containment -and -not $check.Containment.Dpi) { Add-DpiOverride $exe; $notes.Add("high-DPI fix added") }
        if ($Settings.SaveChoice -eq "reset") {
            $target = Get-ConvertedSaveTarget $Folders.DataDir (Get-TitleId $Folders.GameDir)
            foreach ($line in @(Reset-ConvertedSave $paths.ConvertedSaveDir $target $paths.SaveAsideDir)) { $notes.Add($line) }
        }
        $state.ExeSha = Get-FileSha256 $exe $HashCache
        $state.Notes = $notes.ToArray()
        if (Get-Command -Name Sync-RebarManagedMods -CommandType Function -ErrorAction SilentlyContinue) {
            Sync-RebarManagedMods $exe
        }
        $runEnv = Get-GameEnvironment $Settings $Folders
        Initialize-MfgMenuSeen $runEnv $Folders $exe
        $state.Arguments = Get-GameArguments $Settings $Folders
        Start-RunProcess -State $state -FilePath $exe -Arguments $state.Arguments -Environment $runEnv -RunDir $runDir
    } catch {
        $state.Notes = $notes.ToArray()
        $state.Problems = @("Could not start: $($_.Exception.Message)")
        if (-not $state.Started) { [void](Exit-OwnLock $state.LockPath $state.LockLine); $state.LockLine = "" }
    }
    $state
}

function Get-MfgMenuSeenText([string]$Text) {
    # The text of an RTX40MFG-UI.ini with [Overlay] FirstLaunchMenuShown=1, so the MFG Unlocker does
    # not open its menu over the game on the first start (it stays open-able with its own hotkey),
    # or $null when the text already says so.
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($l in @($Text -split "\r?\n")) { $lines.Add($l) }
    if ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq "") { $lines.RemoveAt($lines.Count - 1) }
    $section = ""
    $overlayEnd = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $t = $lines[$i].Trim()
        if ($t.StartsWith("[")) { $section = $t.ToLowerInvariant(); continue }
        if ($section -eq "[overlay]") {
            $overlayEnd = $i + 1
            $eq = $t.IndexOf("=")
            if ($eq -gt 0 -and $t.Substring(0, $eq).Trim() -ieq "FirstLaunchMenuShown") {
                if ($t.Substring($eq + 1).Trim() -eq "1") { return $null }
                $lines[$i] = "FirstLaunchMenuShown=1"
                return (($lines -join "`r`n") + "`r`n")
            }
        }
    }
    if ($overlayEnd -lt 0) {
        for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i].Trim() -ieq "[overlay]") { $overlayEnd = $i + 1; break } }
    }
    if ($overlayEnd -ge 0) { $lines.Insert($overlayEnd, "FirstLaunchMenuShown=1") }
    else {
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1].Trim() -ne "") { $lines.Add("") }
        $lines.Add("[Overlay]"); $lines.Add("FirstLaunchMenuShown=1")
    }
    ($lines -join "`r`n") + "`r`n"
}

function Initialize-MfgMenuSeen($RunEnv, $Folders, [string]$Exe) {
    # With the MFG Unlocker on (REBAR_MFG_UNLOCKER set on, or unset with an unlocker in rebar's own
    # folder or in mfg\), keep its first-launch menu closed: RTX40MFG-UI.ini in the working folder
    # gets FirstLaunchMenuShown=1. A file that cannot be read is left alone. Never throws.
    try {
        $mode = if ($RunEnv.Contains("REBAR_MFG_UNLOCKER")) { ([string]$RunEnv["REBAR_MFG_UNLOCKER"]).ToLowerInvariant() } else { "" }
        if ($mode -in @("0", "off", "false", "no")) { return }
        $root = [string]$Folders.Root
        if ($root -eq "") { return }
        if ($mode -eq "") {
            $exeDir = if ($Exe -ne "") { [IO.Path]::GetDirectoryName($Exe) } else { "" }
            $present = [IO.File]::Exists([IO.Path]::Combine($root, "mfg\MFGUnlocker.dll")) -or
                ($exeDir -and ([IO.File]::Exists([IO.Path]::Combine($exeDir, "mfg\MFGUnlocker.dll")) -or [IO.File]::Exists([IO.Path]::Combine($exeDir, "winmm.dll"))))
            if (-not $present) { return }
        }
        $ini = [IO.Path]::Combine($root, "RTX40MFG-UI.ini")
        $text = ""
        if ([IO.File]::Exists($ini)) { $text = [IO.File]::ReadAllText($ini) }
        $seen = Get-MfgMenuSeenText $text
        if ($null -ne $seen) { [IO.File]::WriteAllText($ini, $seen, (New-Object Text.UTF8Encoding($false))) }
    } catch { }
}

function Get-FreeRunDir([string]$RunsDir) {
    # <RunsDir>\<yyyyMMdd-HHmmss>-play, with -2, -3 ... when two starts share a second. Creates nothing.
    $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $dir = [IO.Path]::Combine($RunsDir, "$stamp-play")
    $n = 1
    while ([IO.Directory]::Exists($dir)) { $n++; $dir = [IO.Path]::Combine($RunsDir, "$stamp-play-$n") }
    $dir
}

function Start-RunProcess($State, [string]$FilePath, [string]$Arguments, $Environment, [string]$RunDir = "") {
    # Starts any program as the run's game. With KeepLogs on: the run folder ($RunDir, else a new
    # one), env.txt, game.log (stderr), game.out (stdout) and, with Evidence, the evidence thread.
    # With KeepLogs off: no folder and no files; stderr and stdout are only drained, and State.Dir
    # stays "". Start-Run calls it for rebar.exe; tests call it directly with cmd.exe. Throws
    # when the program does not start (nothing is left running then).
    $keep = [bool]$State.Settings.KeepLogs
    $errPath = ""; $outPath = ""
    if ($keep) {
        $dir = $RunDir
        if ($dir -eq "") { $dir = Get-FreeRunDir (Get-RunsDir $State.Folders $State.Settings) }
        [void][IO.Directory]::CreateDirectory($dir)
        $State.Dir = $dir
        $State.Name = [IO.Path]::GetFileName($dir)
        [IO.File]::WriteAllLines([IO.Path]::Combine($dir, "env.txt"), [string[]]@($Environment.Keys | ForEach-Object { "$_=$($Environment[$_])" }))
        $errPath = [IO.Path]::Combine($dir, "game.log")
        $outPath = [IO.Path]::Combine($dir, "game.out")
    } else {
        # A name for the status line only; nothing on disk carries it.
        $State.Name = (Get-Date -Format "yyyyMMdd-HHmmss") + "-play"
    }
    $State.LastLog = $errPath
    $State.Environment = $Environment
    $logged = Start-LoggedProcess $FilePath $Arguments $Environment $errPath $outPath ([string]$State.Folders.Root)
    $p = $logged.Process
    $State.Logged = $logged
    $State.Process = $p
    $State.ExeName = [IO.Path]::GetFileName($FilePath)
    $State.StartTime = $p.StartTime
    $State.Clock = [System.Diagnostics.Stopwatch]::StartNew()   # the wall clock can jump (dual boot)
    $State.Started = $true
    if ($keep -and $State.Settings.Evidence) {
        try { $State.Evidence = Start-Evidence $dir ([int]$State.Settings.ShotEvery) $p.Id }
        catch { $State.Errors.Add("evidence did not start: $($_.Exception.Message)") }
    }
}

function Open-RunLogs($State, [string]$RunsDir) {
    # Run logs switched on while a run that started without them goes on: makes its run folder in
    # $RunsDir (named as the run is), writes env.txt, and hands the output held in memory since
    # the start to game.log and game.out, which the game then writes on into. From then on the run
    # is as one started with logs: Update-Run reads fps from game.log, Complete-Run writes
    # result.json. The game keeps the REBAR_LOG it started with (env.txt says which). Returns the
    # run folder, or "" when there is nothing to open: no run, ended, or a folder already.
    if ($null -eq $State -or -not $State.Started -or $State.Completed -or $State.Dir -ne "" -or $null -eq $State.Logged) { return "" }
    $logged = $State.Logged
    if (-not ($logged.ErrFile -is [RebarLogSink]) -or -not ($logged.OutFile -is [RebarLogSink])) { return "" }
    $dir = [IO.Path]::Combine($RunsDir, $State.Name)
    if ($State.Name -eq "" -or [IO.Directory]::Exists($dir)) { $dir = Get-FreeRunDir $RunsDir }
    [void][IO.Directory]::CreateDirectory($dir)
    $envLines = @()
    if ($null -ne $State.Environment) { $envLines = @($State.Environment.Keys | ForEach-Object { "$_=$($State.Environment[$_])" }) }
    [IO.File]::WriteAllLines([IO.Path]::Combine($dir, "env.txt"), [string[]]$envLines)
    $errPath = [IO.Path]::Combine($dir, "game.log")
    $logged.ErrFile.Attach((New-LogFileStream $errPath))
    $logged.OutFile.Attach((New-LogFileStream ([IO.Path]::Combine($dir, "game.out"))))
    $State.Dir = $dir
    $State.Name = [IO.Path]::GetFileName($dir)
    $State.LastLog = $errPath
    # The run's own copy of the settings: it keeps logs from now (the fps readout reads game.log).
    $State.Settings.KeepLogs = $true
    $level = ""
    if ($null -ne $State.Environment -and $State.Environment.Contains("REBAR_LOG")) { $level = [string]$State.Environment["REBAR_LOG"] }
    $note = "run logs switched on during the run"
    if ($level -ne "") { $note += " (the game logs at REBAR_LOG=$level, as it was started)" }
    $State.Notes = @($State.Notes) + @($note)
    $dir
}

function Get-AvailableMemoryGB($State) {
    if ($null -eq $State.Memory) {
        Add-Type -AssemblyName Microsoft.VisualBasic
        $State.Memory = New-Object Microsoft.VisualBasic.Devices.ComputerInfo
    }
    $State.Memory.AvailablePhysicalMemory / 1GB
}

function Update-Run($State) {
    # Once a second while the game runs. Follows a relaunch, tracks memory and fps, stops the game
    # under the memory guard, and completes the run once the game (and any relaunch) has ended.
    # Returns the state; State.Completed says the run is over.
    if (-not $State.Started -or $State.Completed) { return $State }
    $p = $State.Process
    if ($p.HasExited) {
        # A relaunched game keeps the same stderr/stdout pipes, so game.log carries on: follow it.
        $next = Get-RelaunchedProcess $p.Id $State.ExeName $State.StartTime
        if ($null -eq $next) { [void](Complete-Run $State); return $State }
        $State.Relaunches++
        $State.Process = $next
        $State.StartTime = $next.StartTime
        if ($null -ne $State.Evidence) { $State.Evidence.Shared.GamePid = $next.Id }
        $p.Dispose()
        $p = $next
    }
    $p.Refresh()
    try { $State.PrivateGB = $p.PrivateMemorySize64 / 1GB } catch [System.InvalidOperationException] { }   # exited just now
    $State.AvailableGB = Get-AvailableMemoryGB $State
    if ($State.PrivateGB -gt $State.PeakPrivate) { $State.PeakPrivate = $State.PrivateGB }
    if ($State.AvailableGB -lt $State.MinAvailable) { $State.MinAvailable = $State.AvailableGB }
    if (Test-FpsLogged $State.Settings) {
        $tail = Read-LogTail $State.LastLog
        $fps = Get-FpsFromLogText $tail
        # Also follow play.log (session watch under DataDir, or beside the run) when game.log has none.
        if ($fps -eq "") {
            foreach ($cand in @(
                    $(if ([string]$State.Dir -ne "") { [IO.Path]::Combine([string]$State.Dir, "play.log") } else { "" }),
                    $(if ($null -ne $State.Folders -and [string]$State.Folders.DataDir -ne "") { [IO.Path]::Combine([string]$State.Folders.DataDir, "play.log") } else { "" })
                )) {
                if ($cand -eq "" -or -not [IO.File]::Exists($cand)) { continue }
                $tail2 = Read-LogTail $cand
                $fps = Get-FpsFromLogText $tail2
                if ($fps -ne "") { $tail = $tail2; break }
            }
        }
        if ($fps -ne "") { $State.Fps = $fps; $State.ShownFps = Get-ShownFpsFromLogText $tail }
    }
    if ($State.Settings.GuardOn -and $State.AvailableGB -lt $State.Settings.GuardGB) {
        Stop-Run $State "memory guard (under $($State.Settings.GuardGB) GB available)"
    }
    $State
}

function Stop-Run($State, [string]$Reason = "stopped from the launcher") {
    # Ends the game and every process it started (taskkill /T /F). Does nothing once it ended.
    if (-not $State.Started -or $State.Completed -or $null -eq $State.Process) { return }
    $State.StopReason = $Reason
    $p = $State.Process
    $code = -1
    try { $code = Invoke-TaskKillTree $p.Id } catch { $State.Errors.Add("taskkill failed: $($_.Exception.Message)") }
    if ($code -ne 0) {
        try { if (-not $p.HasExited) { $p.Kill() } } catch [System.InvalidOperationException] { }   # it already exited
    }
}

function Complete-Run($State) {
    # Ends the run's bookkeeping. Never throws: each step runs on its own, its failure is noted in
    # State.Errors and result.json, and result.json is always written when the run has a folder
    # (KeepLogs on). Safe to call twice.
    if (-not $State.Started -or $State.Completed) { return $State }
    $State.Completed = $true
    $p = $State.Process
    try { [void]$p.WaitForExit(5000) } catch { $State.Errors.Add("wait: $($_.Exception.Message)") }
    if ($null -ne $State.Evidence) {
        try { Stop-Evidence $State.Evidence } catch { $State.Errors.Add("evidence: $($_.Exception.Message)") }
    }
    try { Close-LoggedProcess $State.Logged } catch { $State.Errors.Add("logs: $($_.Exception.Message)") }
    try { if ($State.LockLine -ne "") { [void](Exit-OwnLock $State.LockPath $State.LockLine); $State.LockLine = "" } }
    catch { $State.Errors.Add("rebar.lock: $($_.Exception.Message)") }
    try { $State.ExitCode = $p.ExitCode } catch { $State.Errors.Add("exit code: $($_.Exception.Message)") }
    if ($State.StopReason -eq "exited" -and $null -ne $State.ExitCode -and [int]$State.ExitCode -ne 0) {
        # What the exit code most likely means, with the end of the log to tell causes apart.
        try {
            $diagTail = ""
            try { $diagTail = Read-LogTail $State.LastLog } catch { }
            $State.Diagnosis = Get-RunExitDiagnosis $State.ExitCode $diagTail
        } catch { $State.Errors.Add("diagnosis: $($_.Exception.Message)") }
    }
    if ($State.Dir -eq "") {
        # KeepLogs off: nothing is written.
        try { $p.Dispose() } catch { $State.Errors.Add("dispose: $($_.Exception.Message)") }
        $State.Process = $null
        return $State
    }
    $State.ResultPath = [IO.Path]::Combine($State.Dir, "result.json")
    try {
        $seconds = 0
        if ($null -ne $State.Clock) { $seconds = [int]$State.Clock.Elapsed.TotalSeconds }
        $result = [ordered]@{
            run = $State.Name; exe = $State.Exe; exe_sha256 = $State.ExeSha
            preset = [string]$State.Settings.Preset; preset_modified = [bool]$State.PresetModified
            console = [string]$State.Settings.Console; arguments = [string]$State.Arguments
            advanced_logging = [bool]$State.Settings.AdvancedLogging; log = [string]$State.Settings.LogLevel
            stop = $State.StopReason; exit_code = $State.ExitCode; diagnosis = [string]$State.Diagnosis; seconds = $seconds
            peak_private_gb = [math]::Round($State.PeakPrivate, 2); min_available_gb = [math]::Round($State.MinAvailable, 2)
            relaunches = $State.Relaunches; backup = [string]$State.Backup; launcher_version = (Get-RebarVersion)
            notes = @($State.Notes); errors = @($State.Errors)
        }
        Write-JsonFile $result $State.ResultPath
    } catch {
        $State.Errors.Add("result.json: $($_.Exception.Message)")
        # The short form, so a result exists whatever failed above.
        try { [IO.File]::WriteAllText($State.ResultPath, ('{"run":"' + $State.Name + '","stop":"' + $State.StopReason + '","error":"result.json could not be written in full"}')) }
        catch { $State.Errors.Add("result.json (short form): $($_.Exception.Message)") }
    } finally {
        try { $p.Dispose() } catch { $State.Errors.Add("dispose: $($_.Exception.Message)") }
        $State.Process = $null
    }
    $State
}
