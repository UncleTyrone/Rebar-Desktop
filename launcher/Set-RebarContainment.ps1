# Set-RebarContainment.ps1: block one rebar.exe from the network (outbound and inbound Windows
# Firewall rules on its exact path, every profile) and print the rules and whether the firewall is
# on. Needs an elevated PowerShell. Re-running replaces the rules of that exe path only, including
# the old launcher's "cgbj-block" rules on the same path.
#
#   Set-RebarContainment.ps1 -Exe C:\Rebar\builds\<name>\rebar.exe
[CmdletBinding()]
param([Parameter(Mandatory = $true)][string]$Exe)
Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$principal = New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    [Console]::Error.WriteLine("Refused: firewall rules need an administrator PowerShell (Run as administrator).")
    exit 1
}
if ($Exe -notmatch '^[A-Za-z]:\\[^<>"|?*\x00-\x1F]+$') {
    [Console]::Error.WriteLine("Refused: '$Exe' is not an absolute path on a drive (like C:\Rebar\builds\<name>\rebar.exe).")
    exit 1
}
if (-not [IO.File]::Exists($Exe)) {
    [Console]::Error.WriteLine("Refused: no file at $Exe.")
    exit 1
}
$Exe = [IO.Path]::GetFullPath($Exe)
$name = "rebar-block " + [IO.Path]::GetFileName([IO.Path]::GetDirectoryName($Exe))

function Get-BlockRule {
    # Our rules (rebar-block, or the old cgbj-block) on this exact exe path. Matched by path,
    # never by name: build folders share name prefixes (x and x-diag), and two work folders can
    # hold a build of the same name.
    @(Get-NetFirewallRule -DisplayName "rebar-block *" -ErrorAction SilentlyContinue) +
    @(Get-NetFirewallRule -DisplayName "cgbj-block *" -ErrorAction SilentlyContinue) | Where-Object {
        [string]::Equals([string]($_ | Get-NetFirewallApplicationFilter).Program, $Exe, [StringComparison]::OrdinalIgnoreCase)
    }
}

Get-BlockRule | Remove-NetFirewallRule
New-NetFirewallRule -DisplayName "$name out" -Direction Outbound -Program $Exe -Action Block -Profile Any | Out-Null
New-NetFirewallRule -DisplayName "$name in" -Direction Inbound -Program $Exe -Action Block -Profile Any | Out-Null
Get-BlockRule | ForEach-Object {
    "{0}: {1} {2} enabled={3} program={4}" -f $_.DisplayName, $_.Direction, $_.Action, $_.Enabled, $Exe
}
# The firewall must be on for the rules to mean anything.
Get-NetFirewallProfile | ForEach-Object { "profile {0}: enabled={1}" -f $_.Name, $_.Enabled }
