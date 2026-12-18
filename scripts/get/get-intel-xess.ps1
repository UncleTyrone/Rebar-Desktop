# get-intel-xess.ps1 - fetches Intel XeSS 3.0.2 (Super Resolution + XeSS Frame Generation + XeLL).
#
# WHAT: libxess.dll, libxess_fg.dll, libxell.dll, and LICENSE.txt from Intel XeSS SDK v3.0.2 (pinned SHA-256).
#       Supports XeSS upscaling on NVIDIA/AMD/Intel and XeSS Frame Generation (2x on NVIDIA/AMD, 2x-4x on Intel Arc).
# FROM: https://github.com/intel/xess/releases/download/v3.0.2/XeSS_SDK_3.0.2.zip
# WHERE: <folder of rebar.exe>\xess\ (or REBAR_XESS_PATH / %LOCALAPPDATA%\rebar\xess with -Fallback).
#
# USAGE:  get-intel-xess.ps1 [-ExeDir <folder of rebar.exe>] [-Exe <path to rebar.exe>] [-To <folder>] [-Force]
#                            [-Check] [-Fallback] [-Proxy <url>] [-Log <file>] [-SkipSignatureCheck]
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

$ver = '3.0.2'
$url = "https://github.com/intel/xess/releases/download/v$ver/XeSS_SDK_$ver.zip"
$archiveSha = '88B8A373F30E33F3558A77A93E634F11B8132FC3047EA1A8EDEEAD32B8471990'
$items = @(
    @{ Pattern = '(^|/)bin/libxess\.dll$';    Name = 'libxess.dll';    Sha = '251659DD84A3E84DE67C886A4186E01F3ECA49B00641906FE38BB6B807E5D5B7'; Kind = 'pe'; Optional = $false },
    @{ Pattern = '(^|/)bin/libxess_fg\.dll$'; Name = 'libxess_fg.dll'; Sha = 'EC5E0C65E075570C6EDE72618BB666D0BE0C2E10B2EA9762C0FE8CB8E375AB27'; Kind = 'pe'; Optional = $false },
    @{ Pattern = '(^|/)bin/libxell\.dll$';    Name = 'libxell.dll';    Sha = 'D2030DCD694FDA8F2EC7E044B13E6DB8F0B56D4BA9113A5EFAD334E3F3DED8C7'; Kind = 'pe'; Optional = $false },
    @{ Pattern = '(^|/)LICENSE\.txt$';        Name = 'LICENSE.txt';    Sha = '784BE42C39A4A4D03CF85D88E15E59D75828FCA773CE45B8DBFFFBD7EAF208DF'; Kind = '';   Optional = $true }
)

$fetcher = {
    param($dir, $names, $forced)
    Write-Info "Intel XeSS $ver (Super Resolution + Frame Generation + XeLL), from github.com/intel/xess:"
    $want = @($items | Where-Object { $_.Optional -or ($names -contains $_.Name) })
    Install-ZipItems -Url $url -Dir $dir -Items $want -ArchiveName "XeSS_SDK_$ver.zip" `
        -ArchiveSha $archiveSha -WholeNeed 350MB
}

$code = Invoke-FetchMain {
    $ctx = New-RuntimeContext -ExeDir $ExeDir -Exe $Exe
    Invoke-RuntimeFetch -Id 'xess' -StateIds @('xess') -Title "Intel XeSS $ver" -DefaultSub 'xess' `
        -EnvVar 'REBAR_XESS_PATH' -FallbackSub 'xess' -NeedBytes 350MB -Fetcher $fetcher -Ctx $ctx `
        -To $To -Force:$Force -Check:$Check -UseFallback:$Fallback
}
exit $code
