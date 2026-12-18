# Rebar.ps1: the Rebar Launcher. It is embedded in rebar.exe and extracted to
# %LOCALAPPDATA%\rebar\launcher, where rebar.exe (no arguments, or `rebar.exe launcher`) starts it;
# it can also be run from a repository checkout. Windows PowerShell 5.1 only; nothing is installed.
#
#   Rebar.ps1                 show the window (the desktop shortcut runs this with a hidden console)
#   Rebar.ps1 -RebarExe <p>   the rebar.exe this launcher belongs to (what starts it passes it; the
#                                environment variable REBAR_LAUNCHER_EXE does the same; with neither,
#                                a rebar.exe beside the launcher or in its parent folders)
#   Rebar.ps1 -SelfTest       run every tests\*.Tests.ps1 headless; prints SELFTEST OK and exits 0,
#                                or lists the failures and exits 1. Never starts rebar.exe.
#   Rebar.ps1 -Shots <dir>    passed on (to the window, and to the tests with -SelfTest) for
#                                rendering the window to PNG files in <dir>
#
# Every lib\*.ps1 is dot-sourced here, in name order; they hold functions only.
[CmdletBinding()]
param(
    [switch]$SelfTest,
    [string]$Shots = "",
    [string]$RebarExe = "",
    [switch]$Play,
    [string]$Console = "",
    [switch]$ExitOnClose
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

foreach ($lib in @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot "lib") -Filter "*.ps1" -File | Sort-Object Name)) {
    . $lib.FullName
}

# The process that started the launcher says which rebar.exe it is (read by Resolve-RebarExe).
if ($RebarExe -ne "") { $env:REBAR_LAUNCHER_EXE = $RebarExe }

if ($SelfTest) {
    . (Join-Path $PSScriptRoot "tests\TestHelpers.ps1")
    $RebarShotsDir = $Shots
    $summary = Invoke-RebarTests -TestsDir (Join-Path $PSScriptRoot "tests") -AppRoot $PSScriptRoot
    if ($summary.Failed -eq 0) { exit 0 } else { exit 1 }
}

if (Get-Command -Name Show-RebarWindow -CommandType Function -ErrorAction SilentlyContinue) {
    $windowArgs = @{ AppRoot = $PSScriptRoot }
    if ($Shots -ne "") { $windowArgs.Shots = $Shots }
    if ($Play) { $env:REBAR_AUTO_PLAY = "1" }
    if ($Console -ne "") { $env:REBAR_CLI_CONSOLE = $Console }
    if ($ExitOnClose) { $env:REBAR_EXIT_ON_CLOSE = "1" }
    try {
        Show-RebarWindow @windowArgs
    } catch {
        # A failure before the window's own error handler exists. The shortcut hides the console,
        # so say it in a message box too (not with -Shots, which runs where nobody can answer one).
        $problem = "Rebar could not start: $($_.Exception.Message)`r`n`r`nline $($_.InvocationInfo.ScriptLineNumber): $($_.InvocationInfo.Line.Trim())"
        [Console]::Error.WriteLine($problem)
        if ($Shots -eq "") {
            try { Add-Type -AssemblyName PresentationFramework; [void][System.Windows.MessageBox]::Show($problem, "Rebar") }
            catch { [Console]::Error.WriteLine("The message box failed too: $($_.Exception.Message)") }
        }
        exit 1
    }
    exit 0
}
"The Rebar window is not built yet (no Show-RebarWindow in lib\). Run with -SelfTest to check the rest."
exit 1
