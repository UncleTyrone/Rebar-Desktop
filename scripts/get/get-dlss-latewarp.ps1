# get-dlss-latewarp.ps1 - fetches NVIDIA Reflex 2 Frame Warp 310.7 (nvngx_latewarp.dll).
#
# WHAT: nvngx_latewarp.dll (NVIDIA-signed, pinned SHA-256) for NVIDIA Reflex 2 Frame Warp (frame_warp).
# FROM: https://github.com/skuza-oss/vodka-runtimes/releases/download/latewarp-310.7/nvngx_latewarp.dll
# WHERE: <folder of rebar.exe>\dlss\ (or REBAR_LATEWARP_PATH / REBAR_DLSS_PATH / %LOCALAPPDATA%\rebar\dlss).
#
# USAGE:  get-dlss-latewarp.ps1 [-ExeDir <folder of rebar.exe>] [-Exe <path to rebar.exe>] [-To <folder>] [-Force]
#                               [-Check] [-Fallback] [-Proxy <url>] [-Log <file>] [-SkipSignatureCheck]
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

$url = 'https://github.com/skuza-oss/vodka-runtimes/releases/download/latewarp-310.7/nvngx_latewarp.dll'
$sha = '4CD075C1602458F731480DB39C8C84965FB15C36E77C5ECC3304A6C199A893D2'

$fetcher = {
    param($dir, $names, $forced)
    Write-Info 'NVIDIA Reflex 2 Frame Warp 310.7, from github.com/skuza-oss/vodka-runtimes (about 16 MB):'
    Receive-Pinned -Url $url -Dir $dir -Name 'nvngx_latewarp.dll' -Sha256 $sha -Kind 'nvidia' -Note ', signed by NVIDIA'
}

$code = Invoke-FetchMain {
    $ctx = New-RuntimeContext -ExeDir $ExeDir -Exe $Exe
    Invoke-RuntimeFetch -Id 'dlss-latewarp' -StateIds @('dlss-latewarp') -Title 'NVIDIA Reflex 2 Frame Warp 310.7' -DefaultSub 'dlss' `
        -EnvVar 'REBAR_DLSS_PATH' -FallbackSub 'dlss' -NeedBytes 50MB -Fetcher $fetcher -Ctx $ctx `
        -To $To -Force:$Force -Check:$Check -UseFallback:$Fallback
}
exit $code
