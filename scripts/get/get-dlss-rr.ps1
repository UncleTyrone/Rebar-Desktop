# get-dlss-rr.ps1 - fetches NVIDIA DLSS Ray Reconstruction 310.9.16 (nvngx_dlssd.dll).
#
# WHAT: nvngx_dlssd.dll (NVIDIA-signed, pinned SHA-256) for DLSS Ray Reconstruction (REBAR_RR).
# FROM: https://github.com/NVIDIA/DLSS/raw/9981c6350dc58c0ce21f024fd65e31e851c31689/lib/Windows_x86_64/rel/nvngx_dlssd.dll
# WHERE: <folder of rebar.exe>\dlss\ (or REBAR_DLSS_PATH / %LOCALAPPDATA%\rebar\dlss with -Fallback).
#
# USAGE:  get-dlss-rr.ps1 [-ExeDir <folder of rebar.exe>] [-Exe <path to rebar.exe>] [-To <folder>] [-Force] [-Check]
#                         [-Fallback] [-Proxy <url>] [-Log <file>] [-SkipSignatureCheck]
param(
    [string]$To = '',
    [string]$ExeDir = '',
    [string]$Exe = '',
    [switch]$Force,
    [switch]$Check,
    [switch]$Fallback,
    [string]$Proxy = '',
    [string]$Log = '',
    [switch]$SkipSignatureCheck
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'get-common.ps1')
Initialize-Fetch -Log $Log -Proxy $Proxy -SkipSignatureCheck:$SkipSignatureCheck

$url = 'https://github.com/NVIDIA/DLSS/raw/9981c6350dc58c0ce21f024fd65e31e851c31689/lib/Windows_x86_64/rel/nvngx_dlssd.dll'
$sha = 'B49435AE346F227FEAFE7BBE937D88277EA0EE7323975EC06488F377FDB46CEE'

$fetcher = {
    param($dir, $names, $forced)
    Write-Info 'NVIDIA DLSS Ray Reconstruction 310.9.16, from github.com/NVIDIA/DLSS (about 165 MB):'
    Receive-Pinned -Url $url -Dir $dir -Name 'nvngx_dlssd.dll' -Sha256 $sha -Kind 'nvidia' -Note ', signed by NVIDIA'
}

$code = Invoke-FetchMain {
    $ctx = New-RuntimeContext -ExeDir $ExeDir -Exe $Exe
    Invoke-RuntimeFetch -Id 'dlss-rr' -StateIds @('dlss-rr') -Title 'NVIDIA DLSS Ray Reconstruction 310.9.16' -DefaultSub 'dlss' `
        -EnvVar 'REBAR_DLSS_PATH' -FallbackSub 'dlss' -NeedBytes 250MB -Fetcher $fetcher -Ctx $ctx `
        -To $To -Force:$Force -Check:$Check -UseFallback:$Fallback
}
exit $code
