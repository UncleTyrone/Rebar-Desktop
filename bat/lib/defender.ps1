<#
.SYNOPSIS
  Step 2b: add or remove the Windows Defender exclusion for the pipeline cache
  folder. Needs administrator. Folder: env RBAT_PIPELINES.
  Exit codes: 0 done, 1 bad arguments, 2 not administrator, 3 Defender cmdlets
  unavailable (another antivirus manages protection), 4 the change failed.
  Test hook: RBAT_TEST_DEFENDER=1 only prints what would be done.
#>
param([Parameter(Mandatory = $true)][ValidateSet('add', 'remove')][string]$Action)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')

$path = $env:RBAT_PIPELINES
if (-not $path) { Write-Host 'ERROR: RBAT_PIPELINES is not set.'; exit 1 }
if ($env:RBAT_TEST_DEFENDER -eq '1') { Write-Host ('(test) would ' + $Action + ' the Defender exclusion for: ' + $path); exit 0 }
if (-not (Test-IsAdmin)) { Write-Host 'ERROR: this step needs administrator rights.'; exit 2 }
if (-not (Get-Command Add-MpPreference -ErrorAction SilentlyContinue)) {
    Write-Host 'Windows Defender cmdlets are not available (another antivirus may manage protection).'
    Write-Host 'Nothing was changed. Add the folder to that product''s exclusions yourself if you want:'
    Write-Host ('  ' + $path)
    exit 3
}
try {
    if ($Action -eq 'add') { Add-MpPreference -ExclusionPath $path; Write-Host 'Added.' }
    else { Remove-MpPreference -ExclusionPath $path; Write-Host 'Removed.' }
    $now = @((Get-MpPreference).ExclusionPath)
    $has = $now -contains $path
    if ($now.Count -eq 1 -and $now[0] -match 'N/A') { Write-Host '(the exclusion list is hidden by policy or another product; cannot verify)' }
    elseif ($Action -eq 'add' -and -not $has) { Write-Host 'WARNING: the exclusion does not show in the list; Defender may be managed by policy.' }
    elseif ($Action -eq 'remove' -and $has) { Write-Host 'WARNING: the exclusion is still in the list; it may be set by policy.' }
    else { Write-Host ('Excluded folder is now ' + $(if ($has) { 'in' } else { 'not in' }) + ' the list: ' + $path) }
    exit 0
} catch {
    Write-Host ('ERROR: ' + $_.Exception.Message)
    exit 4
}
