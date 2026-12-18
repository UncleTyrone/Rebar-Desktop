# get-amd-fsr.ps1 - fetches AMD's FidelityFX runtime for rebar.exe's FSR upscaling and FSR frame generation.
#
# WHAT: amd_fidelityfx_loader_dx12.dll (the loader rebar.exe loads), amd_fidelityfx_upscaler_dx12.dll (FSR 3.1 / FSR 4
#       upscaler) and amd_fidelityfx_framegeneration_dx12.dll (FSR 3 frame generation): the signed binaries of
#       FidelityFX SDK v2.4.0 (about 87 MB; crates/rebar-gpu/src/ffx.rs: the loader loads the effect libraries from its
#       own folder, and picks the newest version the device has).
# FROM: https://raw.githubusercontent.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK/v2.4.0/Kits/FidelityFX/signedbin/
#       (AMD's own GitHub, direct raw URLs, no GitHub API).
# LICENCE: AMD's (docs/license.md of the SDK is saved beside them as amd-fidelityfx-license.md: read it). This
#       repository does not carry them; each machine gets them from AMD directly.
# WHERE: <folder of rebar.exe>\fsr\ . rebar.exe finds that folder by itself; REBAR_FSR_PATH names another one. If the
#       folder beside rebar.exe is not writable, -Fallback (or -To) uses %LOCALAPPDATA%\rebar\fsr and you set
#       REBAR_FSR_PATH to it.
#
# CHECKS: each file against the SHA-256 this script was written with (the copies tested: FidelityFX SDK v2.4.0) and
#       AMD's Authenticode signature. A file that fails is removed, never installed. An interrupted download leaves
#       only a <name>.<pin>.part file, resumed by the next run.
#
# USAGE:  get-amd-fsr.ps1 [-ExeDir <folder of rebar.exe>] [-Exe <path to rebar.exe>] [-To <folder>] [-Force] [-Check]
#                         [-Fallback] [-Proxy <url>] [-Log <file>] [-SkipSignatureCheck]
#   -To       the folder to put the files in (default <ExeDir>\fsr, or the folder REBAR_FSR_PATH names)
#   -Check    report only; exit 0 if present and valid, 2 if not
# EXIT CODES: 0 ok (including "already supplied, nothing to do")  1 bad arguments  2 -Check: not present
#             3 network failure  4 verification failure (hash / signature / size / 404)  5 target not writable
#             6 not enough disk space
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

$tag = 'v2.4.0'
$base = "https://raw.githubusercontent.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK/$tag/Kits/FidelityFX"
# SHA-256 of the signed binaries of FidelityFX SDK v2.4.0 (loader 2.3.0.4555, upscaler 4.1.2.4555, frame generation 4.0.2.4555).
$pins = [ordered]@{
    'amd_fidelityfx_loader_dx12.dll'          = 'E2191D3C0828BE45EB8AFFD4E3EC0378F2293ADC345B772A7170EDCF3B021ECB'
    'amd_fidelityfx_upscaler_dx12.dll'        = 'AAD4FCCCCB29084A655F9A4F9F613BD22C8C03FB4A0F8840148CC6543B4CCACE'
    'amd_fidelityfx_framegeneration_dx12.dll' = 'E6843252F58B0341A0D80F6A20BC0D840643EE95BC48C22CAC08745344577BB6'
}

$fetcher = {
    param($dir, $names, $forced)
    Write-Info "AMD FSR 3 / FSR 4 (FidelityFX SDK $tag), from github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK (about 87 MB):"
    foreach ($name in $pins.Keys) {
        if ($names -notcontains $name) { continue }
        Receive-Pinned -Url "$base/signedbin/$name" -Dir $dir -Name $name -Sha256 $pins[$name] -Kind 'amd' -Note ', signed by AMD'
    }
    try {
        $lic = Join-Path $dir 'amd-fidelityfx-license.md'
        Receive-File "$base/docs/license.md" ($lic + '.part')
        Move-Item -LiteralPath ($lic + '.part') -Destination $lic -Force
        Write-Info "  licence: $lic"
    } catch {
        Remove-Quietly (Join-Path $dir 'amd-fidelityfx-license.md.part')
        Write-Info "  (AMD's licence text could not be fetched: $($_.Exception.Message))"
    }
}

$code = Invoke-FetchMain {
    $ctx = New-RuntimeContext -ExeDir $ExeDir -Exe $Exe
    Invoke-RuntimeFetch -Id 'fsr' -StateIds @('fsr') -Title "AMD FidelityFX $tag" -DefaultSub 'fsr' `
        -EnvVar 'REBAR_FSR_PATH' -FallbackSub 'fsr' -NeedBytes 130MB -Fetcher $fetcher -Ctx $ctx `
        -To $To -Force:$Force -Check:$Check -UseFallback:$Fallback
}
exit $code
