# Build-Exe.ps1: compiles Rebar-Launcher.exe and Install-Rebar.exe using Windows'
# built-in .NET Framework 4.x C# compiler (no external tools required, no console flash).
[CmdletBinding()]
param([string]$OutDir = "")

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ($OutDir -eq "") { $OutDir = $PSScriptRoot }
$csc = Join-Path $env:SystemRoot "Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if (-not [IO.File]::Exists($csc)) { $csc = Join-Path $env:SystemRoot "Microsoft.NET\Framework\v4.0.30319\csc.exe" }
if (-not [IO.File]::Exists($csc)) { throw "Built-in .NET Framework csc.exe not found." }

$launcherCs = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;
using System.Windows.Forms;

[assembly: AssemblyTitle("Rebar")]
[assembly: AssemblyDescription("Rebar launcher")]
[assembly: AssemblyProduct("Rebar")]
[assembly: AssemblyCompany("Rebar contributors")]
[assembly: AssemblyCopyright("Rebar contributors. GPL-3.0-or-later")]
[assembly: AssemblyVersion("1.1.0.0")]
[assembly: AssemblyFileVersion("1.1.0.0")]

static class Program
{
    static string QuoteArg(string arg)
    {
        if (string.IsNullOrEmpty(arg)) return "\"\"";
        bool needsQuotes = false;
        foreach (char c in arg)
        {
            if (char.IsWhiteSpace(c) || c == '"') { needsQuotes = true; break; }
        }
        if (!needsQuotes) return arg;
        var sb = new StringBuilder();
        sb.Append('"');
        int bs = 0;
        foreach (char c in arg)
        {
            if (c == '\\') { bs++; }
            else if (c == '"') { sb.Append('\\', bs * 2 + 1); sb.Append('"'); bs = 0; }
            else { if (bs > 0) { sb.Append('\\', bs); bs = 0; } sb.Append(c); }
        }
        if (bs > 0) sb.Append('\\', bs * 2);
        sb.Append('"');
        return sb.ToString();
    }

    [STAThread]
    static int Main(string[] args)
    {
        string dir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\', '/');
        string script = Path.Combine(dir, "Rebar.ps1");
        if (!File.Exists(script))
        {
            MessageBox.Show(
                "Rebar.ps1 was not found next to Rebar-Launcher.exe.\n\nKeep Rebar-Launcher.exe inside the extracted Rebar launcher folder.",
                "Rebar Launcher",
                MessageBoxButtons.OK,
                MessageBoxIcon.Error);
            return 1;
        }

        string winDir = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        string ps = Path.Combine(winDir, @"System32\WindowsPowerShell\v1.0\powershell.exe");
        if (!File.Exists(ps)) ps = "powershell.exe";

        var sb = new StringBuilder();
        sb.Append("-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File ");
        sb.Append(QuoteArg(script));
        if (args != null)
        {
            foreach (string a in args)
            {
                sb.Append(' ');
                sb.Append(QuoteArg(a));
            }
        }

        var psi = new ProcessStartInfo
        {
            FileName = ps,
            Arguments = sb.ToString(),
            WorkingDirectory = dir,
            UseShellExecute = false,
            CreateNoWindow = true,
            WindowStyle = ProcessWindowStyle.Hidden
        };

        try
        {
            using (Process p = Process.Start(psi))
            {
                if (p == null) return 1;
                p.WaitForExit();
                return p.ExitCode;
            }
        }
        catch (Exception ex)
        {
            MessageBox.Show(
                "Could not start Rebar Launcher:\n\n" + ex.Message,
                "Rebar Launcher",
                MessageBoxButtons.OK,
                MessageBoxIcon.Error);
            return 1;
        }
    }
}
'@

$installerCs = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;
using System.Windows.Forms;

[assembly: AssemblyTitle("Install Rebar")]
[assembly: AssemblyDescription("Installs the Rebar launcher shortcuts")]
[assembly: AssemblyProduct("Rebar")]
[assembly: AssemblyCompany("Rebar contributors")]
[assembly: AssemblyCopyright("Rebar contributors. GPL-3.0-or-later")]
[assembly: AssemblyVersion("1.1.0.0")]
[assembly: AssemblyFileVersion("1.1.0.0")]

static class Program
{
    static string QuoteArg(string arg)
    {
        var sb = new StringBuilder();
        sb.Append('"');
        int bs = 0;
        foreach (char c in arg)
        {
            if (c == '\\') { bs++; }
            else if (c == '"') { sb.Append('\\', bs * 2 + 1); sb.Append('"'); bs = 0; }
            else { if (bs > 0) { sb.Append('\\', bs); bs = 0; } sb.Append(c); }
        }
        if (bs > 0) sb.Append('\\', bs * 2);
        sb.Append('"');
        return sb.ToString();
    }

    [STAThread]
    static int Main()
    {
        string dir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\', '/');
        string script = Path.Combine(dir, "Install-Rebar.ps1");
        if (!File.Exists(script))
        {
            MessageBox.Show(
                "Install-Rebar.ps1 was not found next to Install-Rebar.exe.\n\nKeep Install-Rebar.exe inside the extracted Rebar launcher folder.",
                "Install Rebar Launcher",
                MessageBoxButtons.OK,
                MessageBoxIcon.Error);
            return 1;
        }

        string winDir = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        string ps = Path.Combine(winDir, @"System32\WindowsPowerShell\v1.0\powershell.exe");
        if (!File.Exists(ps)) ps = "powershell.exe";

        var psi = new ProcessStartInfo
        {
            FileName = ps,
            Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File " + QuoteArg(script),
            WorkingDirectory = dir,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true
        };

        try
        {
            using (Process p = Process.Start(psi))
            {
                if (p == null) return 1;
                string stdout = p.StandardOutput.ReadToEnd().Trim();
                string stderr = p.StandardError.ReadToEnd().Trim();
                p.WaitForExit();
                if (p.ExitCode != 0)
                {
                    MessageBox.Show(
                        "Could not create Rebar Launcher shortcuts:\n\n" + (stderr.Length > 0 ? stderr : stdout),
                        "Install Rebar Launcher",
                        MessageBoxButtons.OK,
                        MessageBoxIcon.Error);
                    return p.ExitCode;
                }
                MessageBox.Show(
                    "Rebar Launcher shortcuts have been added to:\n\n- Windows Start Menu\n- Desktop\n\nYou can now open Rebar Launcher from the Start Menu or Desktop.\nRe-run Install-Rebar.exe if you move this folder.",
                    "Rebar Launcher Installed",
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Information);
                return 0;
            }
        }
        catch (Exception ex)
        {
            MessageBox.Show(
                "Could not run Install-Rebar.ps1:\n\n" + ex.Message,
                "Install Rebar Launcher",
                MessageBoxButtons.OK,
                MessageBoxIcon.Error);
            return 1;
        }
    }
}
'@

$tmpDir = Join-Path ([IO.Path]::GetTempPath()) ("rebar-exe-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
[void][IO.Directory]::CreateDirectory($tmpDir)
try {
    $enc = New-Object System.Text.UTF8Encoding $false
    $launcherSrc = Join-Path $tmpDir "RebarLauncher.cs"
    $installerSrc = Join-Path $tmpDir "InstallRebar.cs"
    [IO.File]::WriteAllText($launcherSrc, $launcherCs, $enc)
    [IO.File]::WriteAllText($installerSrc, $installerCs, $enc)

    # The Rebar logo (ui\Rebar.ico) as the exe icon.
    $iconPath = Join-Path $PSScriptRoot "ui\Rebar.ico"
    $iconArg = if ([IO.File]::Exists($iconPath)) { "/win32icon:$iconPath" } else { "/nologo" }
    $launcherExe = Join-Path $OutDir "Rebar-Launcher.exe"
    $installerExe = Join-Path $OutDir "Install-Rebar.exe"

    $out1 = & $csc /nologo /target:winexe /optimize+ /debug- /platform:anycpu /r:System.Windows.Forms.dll $iconArg "/out:$launcherExe" $launcherSrc 2>&1
    if ($LASTEXITCODE -ne 0) { throw ("csc.exe (launcher) failed:`n" + ($out1 -join "`n")) }

    $out2 = & $csc /nologo /target:winexe /optimize+ /debug- /platform:anycpu /r:System.Windows.Forms.dll $iconArg "/out:$installerExe" $installerSrc 2>&1
    if ($LASTEXITCODE -ne 0) { throw ("csc.exe (installer) failed:`n" + ($out2 -join "`n")) }

    Get-Item -LiteralPath $launcherExe, $installerExe
} finally {
    if (Test-Path -LiteralPath $tmpDir) { Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
}
