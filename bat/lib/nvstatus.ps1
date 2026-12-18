<#
.SYNOPSIS
  Re-reads the NVIDIA shader heap status ("rebar.exe nv-profile", read only,
  no admin needed) and writes RBAT_NV / RBAT_NVLINE / RBAT_SHOW_GPU as a temp
  .cmd (-Out). Needs RBAT_EXE and RBAT_GPUNAME in the environment.
  Exit 0 always (state: set | notset | unavailable).
#>
param([Parameter(Mandatory = $true)][string]$Out)
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'common.ps1')

$s = Get-NvState $env:RBAT_EXE
$show = $env:RBAT_GPUNAME
if (-not $show) { $show = '(not detected)' }
if ($s.State -eq 'set') { $show += ' - shader heap set: ' + $s.Mb + ' MiB' }
elseif ($s.State -eq 'notset') { $show += ' - shader heap NOT set (step 2 recommended)' }
else { $show += ' - shader heap status unavailable' }
$pairs = @(
    @{ Name = 'RBAT_NV'; Value = $s.State },
    @{ Name = 'RBAT_NVLINE'; Value = $s.Line },
    @{ Name = 'RBAT_SHOW_GPU'; Value = $show }
)
Write-SetCmd -Path $Out -Pairs $pairs
exit 0
