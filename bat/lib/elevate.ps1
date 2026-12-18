<#
.SYNOPSIS
  Re-runs Rebar.bat elevated (UAC) for one admin step and waits for it.
  Environment: RBAT_BATFILE (the .bat), RBAT_ROOT, RBAT_EXE, RBAT_ACTION
  (step2 | defender), RBAT_PARAM (2048 | 1024 | add | remove), RBAT_PIPELINES.
  The elevated copy gets them as arguments (a RunAs process does not inherit
  the environment):  Rebar.bat /elevated <action> "<root>" "<exe>" <param> "<pipelines>"

  Exit codes: 0 the elevated run finished, 1 UAC was refused or cancelled,
  2 it could not be started.
  Test hook: RBAT_TEST_ELEVATE=run runs the same command line without UAC
  (as if elevated: RBAT_TEST_ADMIN=1); =refuse behaves like a cancelled UAC.
#>
$ErrorActionPreference = 'Stop'
$bat = $env:RBAT_BATFILE
if (-not $bat -or -not (Test-Path -LiteralPath $bat)) { Write-Host 'ERROR: cannot find Rebar.bat to re-run.'; exit 2 }
$q = [char]34
$cmdline = '/d /c ' + $q + $q + $bat + $q + ' /elevated ' + $env:RBAT_ACTION + ' ' + $q + $env:RBAT_ROOT + $q + ' ' + $q + $env:RBAT_EXE + $q + ' ' + $env:RBAT_PARAM + ' ' + $q + $env:RBAT_PIPELINES + $q + $q

if ($env:RBAT_TEST_ELEVATE -eq 'refuse') { exit 1 }
try {
    if ($env:RBAT_TEST_ELEVATE -eq 'run') {
        $env:RBAT_TEST_ADMIN = '1'
        $p = Start-Process -FilePath $env:ComSpec -ArgumentList $cmdline -Wait -PassThru -NoNewWindow
    } else {
        $p = Start-Process -FilePath $env:ComSpec -ArgumentList $cmdline -Verb RunAs -Wait -PassThru
    }
    exit 0
} catch {
    $m = $_.Exception.Message
    # 1223 = ERROR_CANCELLED: the user said No to the UAC prompt.
    if ($m -match '(?i)cancel|1223|abgebrochen|annul|cancelad') { exit 1 }
    if ($_.Exception -is [System.ComponentModel.Win32Exception] -and $_.Exception.NativeErrorCode -eq 1223) { exit 1 }
    Write-Host ('ERROR: could not start the elevated copy: ' + $m)
    exit 2
}
