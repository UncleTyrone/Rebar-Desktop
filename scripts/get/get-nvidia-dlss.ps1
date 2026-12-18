# get-nvidia-dlss.ps1 - fetches the NVIDIA files rebar.exe's DLSS, DLSS frame generation and Streamline paths load.
#
# WHAT: into ONE FLAT folder (dlss\): the DLSS models nvngx_dlss.dll and nvngx_dlssg.dll (DLSS 310.9.16 and DLSS
#       frame generation), and NVIDIA Streamline 2.14.16's sl.interposer.dll, sl.common.dll, sl.dlss.dll,
#       sl.dlss_g.dll, sl.reflex.dll, sl.pcl.dll (the plugins rebar.exe asks Streamline for are dlss_g, reflex, pcl and
#       common; sl.dlss.dll is kept for completeness). Only these eight DLLs (about 70 MB) are taken out of NVIDIA's
#       263 MB SDK zip, in place where the server allows ranged reads.
# FROM: https://github.com/NVIDIA-RTX/Streamline/releases/download/v2.14.16/streamline-sdk-v2.14.16.zip (NVIDIA's own
#       GitHub; a direct release URL, no GitHub API).
# LICENCE: NVIDIA's (the SDK's license.txt and the DLSS / Reflex licence texts are saved beside the DLLs: read them).
#       This repository does not and may not carry them; each machine gets them from NVIDIA directly.
# WHERE: <folder of rebar.exe>\dlss\ . rebar.exe finds them there by itself (crates/rebar-gpu/src/dlss.rs model_folder,
#       slfg.rs dir()); REBAR_DLSS_PATH names another model folder (and is also one of the places Streamline is looked
#       for), REBAR_STREAMLINE_DIR names Streamline's folder alone. If the folder beside rebar.exe is not writable,
#       -Fallback (or -To) uses %LOCALAPPDATA%\rebar\dlss and you set REBAR_DLSS_PATH to it.
#
# CHECKS: each DLL against the SHA-256 this script was written with, and NVIDIA's Authenticode signature (the DLLs
#       are loaded into the game's process). A file that fails is removed, never installed. Streamline itself also
#       checks sl.interposer.dll's signature when it loads it (REBAR_STREAMLINE_VERIFY=0 skips that, not this).
#
# USAGE:  get-nvidia-dlss.ps1 [-ExeDir <folder of rebar.exe>] [-Exe <path to rebar.exe>] [-To <folder>] [-Force]
#                             [-Check] [-Fallback] [-Proxy <url>] [-Log <file>] [-SkipSignatureCheck]
#   -To       the folder to put the files in (default <ExeDir>\dlss, or the folder REBAR_DLSS_PATH names)
#   -Check    report only; exit 0 if present and valid (or not needed on this PC), 2 if not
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

$tag = 'v2.14.16'
$url = "https://github.com/NVIDIA-RTX/Streamline/releases/download/$tag/streamline-sdk-$tag.zip"
$archiveSize = 276016170
# SHA-256 of the DLLs out of that zip (recorded 2026-12-06). File versions: sl.* 2.14.16.0, nvngx_dlss*.dll 310.9.16.0.
$pins = [ordered]@{
    'sl.interposer.dll' = 'B1D7395AEBD7B9722841D64DCF7433680020B6A8E421F851C16D5BA0C2182EDF'
    'sl.common.dll'     = '38EEA3B4209AFC455636EA372B5933D65FCC13BECEC6C84D101DCFC4D8648F75'
    'sl.dlss.dll'       = '18871EEA87C90345DA97D8109FAA81EA7D5840E8D99B51B55B0E46CFA177F84E'
    'sl.dlss_g.dll'     = '3ED9538DF724993BEA8A050195A6A78B9C8C8A566D5B05ADE477AAB3C390E90F'
    'sl.reflex.dll'     = '443577E869352436FF7EC8F4D9C90418D3E95368436CE219261E0F4F07A38122'
    'sl.pcl.dll'        = '5698C38E722318681F215C9FE68E45B9BEDD51378ACC699D8EEE26E961E57770'
    'nvngx_dlss.dll'    = 'D00B5B0AB29C3CA101B70C3A5ECB3A01B7EF33766A3383A28A18623083E6123E'
    'nvngx_dlssg.dll'   = '8D59D49B36410DD6B62FEF2503A5871D347415BD85D943FA0848563A95DD50C7'
}

$fetcher = {
    param($dir, $names, $forced)
    Write-Info "NVIDIA Streamline $tag with DLSS and frame generation, from github.com/NVIDIA-RTX/Streamline (about 70 MB):"
    $want = @($names | Where-Object { $pins.Contains($_) })
    # sl.dlss.dll is not part of the presence check; it comes along with Streamline's other files.
    if ((@($want | Where-Object { $_ -like 'sl.*' }).Count -gt 0 -or $forced) -and -not ($want -contains 'sl.dlss.dll')) {
        if ($forced -or -not (Test-File (Join-Path $dir 'sl.dlss.dll'))) { $want += 'sl.dlss.dll' }
    }
    if ($want.Count -eq 0) { Write-Info '  (no DLL to fetch)'; return }
    $items = @()
    foreach ($n in $want) {
        $items += @{ Pattern = ('^bin/x64/' + [regex]::Escape($n) + '$'); Name = $n; Sha = $pins[$n]; Kind = 'nvidia'; Optional = $false }
    }
    $items += @{ Pattern = '^license\.txt$'; Name = 'streamline-license.txt'; Sha = ''; Kind = ''; Optional = $true }
    $items += @{ Pattern = '^bin/x64/nvngx_dlss\.license\.txt$'; Name = 'nvngx_dlss.license.txt'; Sha = ''; Kind = ''; Optional = $true }
    $items += @{ Pattern = '^bin/x64/reflex\.license\.txt$'; Name = 'reflex.license.txt'; Sha = ''; Kind = ''; Optional = $true }
    Install-ZipItems -Url $url -Dir $dir -Items $items -ArchiveName "streamline-sdk-$tag.zip" `
        -ArchiveSize $archiveSize -ArchiveSha '' -WholeNeed 700MB
    Write-Info "  licences: streamline-license.txt, nvngx_dlss.license.txt, reflex.license.txt in $dir"
}

$code = Invoke-FetchMain {
    $ctx = New-RuntimeContext -ExeDir $ExeDir -Exe $Exe
    Invoke-RuntimeFetch -Id 'dlss' -StateIds @('dlss', 'streamline') -Title "DLSS + Streamline $tag" -DefaultSub 'dlss' `
        -EnvVar 'REBAR_DLSS_PATH' -FallbackSub 'dlss' -NeedBytes 140MB -Fetcher $fetcher -Ctx $ctx `
        -To $To -Force:$Force -Check:$Check -UseFallback:$Fallback
}
exit $code
