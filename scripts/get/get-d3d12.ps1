# get-d3d12.ps1 - fetches Microsoft's Direct3D 12 Agility SDK runtime for rebar.exe.
#
# WHAT: D3D12Core.dll (and d3d12SDKLayers.dll, the debug layer of the same version) of Agility SDK 1.620.2
#       (D3D12SDKVersion 620), out of Microsoft's own NuGet package Microsoft.Direct3D.D3D12 (about 35 MB; only the
#       two DLLs, about 10 MB, are taken out of it in place when the server allows ranged reads).
# FROM: https://api.nuget.org/v3-flatcontainer/microsoft.direct3d.d3d12/1.620.2/microsoft.direct3d.d3d12.1.620.2.nupkg
# LICENCE: Microsoft's (the package's LICENSE.txt is saved beside the DLLs as microsoft-d3d12-license.txt; the
#       DLLs are redistributable under it). This repository does not carry them; each machine gets them from nuget.org.
# WHERE: <folder of rebar.exe>\D3D12\ . rebar.exe asks Windows for this runtime through the D3D12SDKVersion /
#       D3D12SDKPath exports (apps/rebar/src/agility.rs): it looks ONLY in D3D12\ beside rebar.exe, there is no
#       environment variable. Without it rebar.exe falls back to Windows' own Direct3D 12 runtime (buffer views by
#       element, no ID3D12Device15). If the target is not writable (Program Files), run elevated or copy rebar.exe to
#       a writable folder: there is no other place.
#
# CHECKS: the package (when taken whole) and each DLL against the SHA-256 this script was written with, and
#       D3D12Core.dll against Microsoft's Authenticode signature and its Agility version (VS_FIXEDFILEINFO, read the
#       way agility.rs reads it) - a file that fails is removed, never installed.
#
# USAGE:  get-d3d12.ps1 [-ExeDir <folder of rebar.exe>] [-Exe <path to rebar.exe>] [-To <folder>] [-Force] [-Check]
#                       [-Proxy <url>] [-Log <file>] [-SkipSignatureCheck]
#   -To       the folder to put the files in (default <ExeDir>\D3D12)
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
    [string]$Proxy = '',
    [string]$Log = '',
    [switch]$SkipSignatureCheck
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'get-common.ps1')
Initialize-Fetch -Log $Log -Proxy $Proxy -SkipSignatureCheck:$SkipSignatureCheck

$version = '1.620.2'
# The package, and the files out of it (SHA-256 of the copies recorded 2026-12-06).
$package = '70489669C2BBEAF318B62D72B0AC3E753D521387BFC848C9763791C4E920BFCC'
$packageSize = 35006223
$core = '70A6D47D335B4A15180544C01A35B84474522A369DC582D85FE057313A3AEAA0'
$layers = '3140822F550003D322B0A0681E0C40AF7364C561296A1D7EEB96B3258C9CD32D'
$url = "https://api.nuget.org/v3-flatcontainer/microsoft.direct3d.d3d12/$version/microsoft.direct3d.d3d12.$version.nupkg"

$fetcher = {
    param($dir, $names, $forced)
    Write-Info "Microsoft's Direct3D 12 Agility SDK $version, from nuget.org:"
    $items = @(
        @{ Pattern = '^build/native/bin/x64/D3D12Core\.dll$'; Name = 'D3D12Core.dll'; Sha = $core; Kind = 'agility'; Optional = $false },
        @{ Pattern = '^build/native/bin/x64/d3d12SDKLayers\.dll$'; Name = 'd3d12SDKLayers.dll'; Sha = $layers; Kind = 'microsoft'; Optional = $true },
        @{ Pattern = '^LICENSE\.txt$'; Name = 'microsoft-d3d12-license.txt'; Sha = ''; Kind = ''; Optional = $true }
    )
    Install-ZipItems -Url $url -Dir $dir -Items $items -ArchiveName "microsoft.direct3d.d3d12.$version.nupkg" `
        -ArchiveSize $packageSize -ArchiveSha $package -WholeNeed 120MB
    Write-Info "  licence: $(Join-Path $dir 'microsoft-d3d12-license.txt')"
}

$code = Invoke-FetchMain {
    $ctx = New-RuntimeContext -ExeDir $ExeDir -Exe $Exe
    Invoke-RuntimeFetch -Id 'd3d12' -StateIds @('d3d12') -Title "D3D12 Agility SDK $version" -DefaultSub 'D3D12' `
        -EnvVar '' -FallbackSub '' -NeedBytes 40MB -Fetcher $fetcher -Ctx $ctx `
        -To $To -Force:$Force -Check:$Check
}
exit $code
