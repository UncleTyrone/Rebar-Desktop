<#
  silent-choice.ps1 - builds a silent replacement for choice.exe (once).

  The real choice.exe calls the Beep API for every key it does not offer and at
  the end of redirected input. The launchers (Rebar.bat, Runtimes.bat) put the
  folder of this replacement first on PATH, so every `choice` they run is silent.

  Output: nothing. Exit 0 when the exe is ready, non-zero when it could not be
  built (the caller then carries on with the real choice).
  Location: %RBAT_SILENT_DIR% if set (tests), else %LOCALAPPDATA%\rebar\silent\choice.exe
  (outside the repo). Delete that folder any time; it is rebuilt on the next start.
  Rebuilt only when the exe is missing or older than this script.

  Behaviour: /C /CS /N /M /T /D like the real one. Redirected input: one byte at a
  time, returns the 1-based index of the first offered key, 255 at end of input.
  Console input: Console.ReadKey(true), keys not offered are ignored without sound,
  /T seconds + /D default key are honoured.
#>
$ErrorActionPreference = 'Stop'
try {
    $dir = $env:RBAT_SILENT_DIR
    if (-not $dir) {
        if (-not $env:LOCALAPPDATA) { exit 2 }
        $dir = Join-Path $env:LOCALAPPDATA 'rebar\silent'
    }
    $exe = Join-Path $dir 'choice.exe'
    if ((Test-Path -LiteralPath $exe) -and ((Get-Item -LiteralPath $exe).LastWriteTimeUtc -gt (Get-Item -LiteralPath $PSCommandPath).LastWriteTimeUtc)) { exit 0 }

    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $source = @'
using System;
using System.IO;
using System.Threading;
class SilentChoice {
  static int Main(string[] a) {
    string set = "YN"; bool cs = false, nomsg = false; string msg = ""; int timeout = -1; string def = "";
    for (int i = 0; i < a.Length; i++) {
      string x = a[i]; string u = x.ToUpperInvariant();
      if (u == "/CS") cs = true;
      else if (u == "/N") nomsg = true;
      else if (u.StartsWith("/C")) { if (x.Length > 2 && (x[2] == ':' || x[2] == '=')) set = x.Substring(3); else if (x.Length > 2) set = x.Substring(2); else if (i + 1 < a.Length) set = a[++i]; }
      else if (u == "/M" && i + 1 < a.Length) msg = a[++i];
      else if (u.StartsWith("/M") && x.Length > 2) msg = x.Substring(2).TrimStart(':', '=');
      else if (u == "/T" && i + 1 < a.Length) { int.TryParse(a[++i], out timeout); }
      else if (u == "/D" && i + 1 < a.Length) def = a[++i];
      else if (u.StartsWith("/T") && x.Length > 2) { int.TryParse(x.Substring(2).TrimStart(':', '='), out timeout); }
      else if (u.StartsWith("/D") && x.Length > 2) def = x.Substring(2).TrimStart(':', '=');
    }
    Console.Out.Write(msg);
    if (!nomsg) Console.Out.Write("[" + string.Join(",", set.ToCharArray()) + "]?");
    if (!Console.IsInputRedirected) {
      DateTime end = timeout > 0 ? DateTime.UtcNow.AddSeconds(timeout) : DateTime.MaxValue;
      while (true) {
        if (timeout >= 0 && DateTime.UtcNow >= end && def.Length > 0) {
          int di = cs ? set.IndexOf(def[0]) : set.ToUpperInvariant().IndexOf(char.ToUpperInvariant(def[0]));
          if (di >= 0) { Console.Out.WriteLine(set[di]); return di + 1; }
        }
        if (Console.KeyAvailable) {
          ConsoleKeyInfo k = Console.ReadKey(true);
          char c = k.KeyChar;
          int idx = cs ? set.IndexOf(c) : set.ToUpperInvariant().IndexOf(char.ToUpperInvariant(c));
          if (idx >= 0) { Console.Out.WriteLine(set[idx]); return idx + 1; }
        } else Thread.Sleep(20);
      }
    }
    Stream s = Console.OpenStandardInput();
    byte[] b = new byte[1];
    while (s.Read(b, 0, 1) == 1) {
      char c = (char)b[0];
      int idx = cs ? set.IndexOf(c) : set.ToUpperInvariant().IndexOf(char.ToUpperInvariant(c));
      if (idx >= 0) { Console.Out.WriteLine(set[idx]); return idx + 1; }
    }
    Console.Out.WriteLine();
    return 255;
  }
}
'@
    $tmp = Join-Path $dir ('choice-' + $PID + '.tmp.exe')
    Add-Type -TypeDefinition $source -OutputType ConsoleApplication -OutputAssembly $tmp -ErrorAction Stop
    if (-not (Test-Path -LiteralPath $tmp)) { exit 3 }
    try { Move-Item -LiteralPath $tmp -Destination $exe -Force -ErrorAction Stop }
    catch {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        if (-not (Test-Path -LiteralPath $exe)) { exit 4 }
    }
    exit 0
} catch {
    exit 1
}
