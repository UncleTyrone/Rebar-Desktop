# get-dlss-nr.ps1 - fetches DLSS 5 Neural Rendering 310.9.16 (nvngx_dlssnr.dll).
#
# TWO VARIANTS (same 745 MB archive, different members and install folders):
#   default (dlss-nr):        RTX 50 (Blackwell), NVIDIA-signed OptiScaler/streamline/nvngx_dlssnr.dll
#                             -> <folder of rebar.exe>\dlss\nvngx_dlssnr.dll (or REBAR_DLSS_PATH)
#   -Compat (dlss-nr-compat): RTX 20/30/40, unsigned openNR nvngx_dlssnr.dll
#                             -> <folder of rebar.exe>\dlss-nr-compat\nvngx_dlssnr.dll
#                             (rebar.exe checks <exe_dir>\dlss-nr-compat strictly outside NGX's dlss\ folder!)
#
# FROM: https://github.com/ShyVortex/dlss-unlocked/releases/download/NR-v0.10.11/dlss-unlocked-standalone-NR-v0.10.11.zip
# USAGE:  get-dlss-nr.ps1 [-Compat] [-ExeDir <folder of rebar.exe>] [-Exe <path to rebar.exe>] [-To <folder>] [-Force]
#                         [-Check] [-Fallback] [-Proxy <url>] [-Log <file>] [-SkipSignatureCheck]
param(
    [switch]$Compat,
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

$url = 'https://github.com/ShyVortex/dlss-unlocked/releases/download/NR-v0.10.11/dlss-unlocked-standalone-NR-v0.10.11.zip'
$archiveName = 'dlss-unlocked-standalone-NR-v0.10.11.zip'
$archiveSize = [long]745405590
$archiveSha = 'CCDAEED76F8A1CF4247909B11635B79AA23A727012A7BAF867C8B4796F7488E4'

if ($Compat) {
    $id = 'dlss-nr-compat'
    $title = 'DLSS 5 Neural Rendering 310.9.16 (RTX 20/30/40 openNR)'
    $defaultSub = 'dlss-nr-compat'
    $envVar = ''
    $fallbackSub = ''
    $items = @(
        @{ Pattern = '^nvngx_dlssnr\.dll$'; Name = 'nvngx_dlssnr.dll'; Sha = 'CDFA6C1EC784867182164C7836F324F087B5C9F374D0C9FE46F54999FEABF3ED'; Kind = 'pe'; Optional = $false }
    )
} else {
    $id = 'dlss-nr'
    $title = 'DLSS 5 Neural Rendering 310.9.16 (RTX 50 NVIDIA-signed)'
    $defaultSub = 'dlss'
    $envVar = 'REBAR_DLSS_PATH'
    $fallbackSub = 'dlss'
    $items = @(
        @{ Pattern = '^OptiScaler/streamline/nvngx_dlssnr\.dll$'; Name = 'nvngx_dlssnr.dll'; Sha = '2BC19BC09A7B89DD44F73E2AC0108FCC586E2154BDD0830F242F4F040E28789F'; Kind = 'nvidia'; Optional = $false }
    )
}

$fetcher = {
    param($dir, $names, $forced)
    if ($Compat) {
        # Guard: rebar.exe refuses dlss-nr-compat if it points to the same folder as dlss\ or is a reparse point.
        if (Test-Dir $dir) {
            $di = Get-Item -LiteralPath $dir -Force -ErrorAction SilentlyContinue
            if ($di -and ($di.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                Stop-Fetch $script:ExitTarget "dlss-nr-compat ($dir) must be a real directory, not a symlink or junction."
            }
        }
    }
    Write-Info "$title, from github.com/ShyVortex/dlss-unlocked (range extraction from 745 MB archive):"
    Install-ZipItems -Url $url -Dir $dir -Items $items -ArchiveName $archiveName `
        -ArchiveSize $archiveSize -ArchiveSha $archiveSha -WholeNeed 1100MB
}

$code = Invoke-FetchMain {
    $ctx = New-RuntimeContext -ExeDir $ExeDir -Exe $Exe
    Invoke-RuntimeFetch -Id $id -StateIds @($id) -Title $title -DefaultSub $defaultSub `
        -EnvVar $envVar -FallbackSub $fallbackSub -NeedBytes 500MB -Fetcher $fetcher -Ctx $ctx `
        -To $To -Force:$Force -Check:$Check -UseFallback:$Fallback
}
exit $code
