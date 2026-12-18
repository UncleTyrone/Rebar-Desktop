# get-dlss-int8.ps1 - fetches DLSS INT8 Accelerator 0.4.3-bugfix2 for GeForce RTX 20/30 cards.
#
# WHAT: dlssg_sm86.dll (renamed from version.dll in the release archive so Windows never hijacks version.dll) and its
#       8 pinned backend/kernel/runtime/sr/rr DLLs + THIRD_PARTY_NOTICES.txt.
# FROM: https://github.com/sdli1995/dlssg_for_sm86/releases/download/0.4.3-bugfix2/dlssg-release-0.4.3-bugfix2-x64.zip
# WHERE: <folder of rebar.exe>\dlss-int8\ (or REBAR_DLSS_INT8_DIR / %LOCALAPPDATA%\rebar\dlss-int8 with -Fallback).
#
# USAGE:  get-dlss-int8.ps1 [-ExeDir <folder of rebar.exe>] [-Exe <path to rebar.exe>] [-To <folder>] [-Force]
#                           [-Check] [-Fallback] [-Proxy <url>] [-Log <file>] [-SkipSignatureCheck]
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

$ver = '0.4.3-bugfix2'
$url = "https://github.com/sdli1995/dlssg_for_sm86/releases/download/$ver/dlssg-release-$ver-x64.zip"
$archiveSha = '032735C063D372D52961CA4583D449FA2F800BE74D5D6373DA3EE9B574BC0860'
$items = @(
    @{ Pattern = '^version\.dll$';                             Name = 'dlssg_sm86.dll';                       Sha = '898190FE1521027CD6B3A2A881A2558A993BE7DBF9C94EC90C6128E36F634A56'; Kind = 'pe'; Optional = $false },
    @{ Pattern = '^dlssg_sm86/backend/sm86_backend\.dll$';     Name = 'dlssg_sm86\backend\sm86_backend.dll';  Sha = '2E73FF16DB16CF75BD9AECFDBE918520C112DB4595572602BAB0BE311E472FDB'; Kind = 'pe'; Optional = $false },
    @{ Pattern = '^dlssg_sm86/kernels/fg_kernels\.dll$';       Name = 'dlssg_sm86\kernels\fg_kernels.dll';    Sha = '1B98A185873EDEFBFAC0FBC2874B1DA85289B84C963D340F87C7CC5E7EAFF7B3'; Kind = 'pe'; Optional = $false },
    @{ Pattern = '^dlssg_sm86/runtime/nvngx_dlssg\.dll$';      Name = 'dlssg_sm86\runtime\nvngx_dlssg.dll';   Sha = 'CADEE1AA6DB3907BABDC3285DA2AEBC4553D92B89C38BA3EAE8ABD8BBA1BEA72'; Kind = 'pe'; Optional = $false },
    @{ Pattern = '^dlssg_sm86/sr/nvngx_dlss\.dll$';            Name = 'dlssg_sm86\sr\nvngx_dlss.dll';         Sha = '858CCFF96360C3098DB9264CD6F13D04A027E09B6CE7AD5BBC297570E824B4F2'; Kind = 'pe'; Optional = $false },
    @{ Pattern = '^dlssg_sm86/sr/sr_kernels\.dll$';            Name = 'dlssg_sm86\sr\sr_kernels.dll';         Sha = 'DA77FB2EE39137145545511B8179C85942B32615DDC615DCC4807A9C48801C';   Kind = 'pe'; Optional = $false },
    @{ Pattern = '^dlssg_sm86/rr/nvngx_dlssd\.dll$';           Name = 'dlssg_sm86\rr\nvngx_dlssd.dll';        Sha = '8BE37E0DA7A04852A84E45315F7D231CA59A3C3C71F6B4EA9680E883966B3CBF'; Kind = 'pe'; Optional = $false },
    @{ Pattern = '^dlssg_sm86/rr/rr_kernels\.dll$';            Name = 'dlssg_sm86\rr\rr_kernels.dll';         Sha = '66450C1E516C8341323ADB95EB4B872B8165EE6BEC0EDC0C7919368C94D4CC7A'; Kind = 'pe'; Optional = $false },
    @{ Pattern = '^THIRD_PARTY_NOTICES\.txt$';                 Name = 'THIRD_PARTY_NOTICES.txt';              Sha = '4963071AAD4988B4B2323A35EB36AE0FBB23FABA3D50BE03CF0D85313F5206B9'; Kind = '';   Optional = $true }
)

$fetcher = {
    param($dir, $names, $forced)
    Write-Info "DLSS INT8 Accelerator $ver (RTX 20/30), from github.com/sdli1995/dlssg_for_sm86:"
    $want = @($items | Where-Object { $_.Optional -or ($names -contains $_.Name) })
    Install-ZipItems -Url $url -Dir $dir -Items $want -ArchiveName "dlssg-release-$ver-x64.zip" `
        -ArchiveSha $archiveSha -WholeNeed 200MB
}

$code = Invoke-FetchMain {
    $ctx = New-RuntimeContext -ExeDir $ExeDir -Exe $Exe
    Invoke-RuntimeFetch -Id 'dlss-int8' -StateIds @('dlss-int8') -Title "DLSS INT8 Accelerator $ver" -DefaultSub 'dlss-int8' `
        -EnvVar 'REBAR_DLSS_INT8_DIR' -FallbackSub 'dlss-int8' -NeedBytes 200MB -Fetcher $fetcher -Ctx $ctx `
        -To $To -Force:$Force -Check:$Check -UseFallback:$Fallback
}
exit $code
