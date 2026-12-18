# get-sdl3.ps1 - fetches SDL3 3.4.20 for DualSense and extended controller support.
#
# WHAT: SDL3.dll (64-bit Windows) and sdl3-license.txt (from LICENSE.txt), pinned to release-3.4.20.
# FROM: https://github.com/libsdl-org/SDL/releases/download/release-3.4.20/SDL3-3.4.20-win32-x64.zip
# LICENCE: zlib licence (saved beside SDL3.dll as sdl3-license.txt).
# WHERE: beside rebar.exe (or REBAR_SDL_PATH / %LOCALAPPDATA%\rebar\sdl with -Fallback).
#
# USAGE:  get-sdl3.ps1 [-ExeDir <folder of rebar.exe>] [-Exe <path to rebar.exe>] [-To <folder>] [-Force] [-Check]
#                      [-Fallback] [-Proxy <url>] [-Log <file>] [-SkipSignatureCheck]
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

$ver = '3.4.20'
$url = "https://github.com/libsdl-org/SDL/releases/download/release-$ver/SDL3-$ver-win32-x64.zip"
$items = @(
    @{ Pattern = '(^|/)SDL3\.dll$';    Name = 'SDL3.dll';         Sha = '66844F10251CC1C10619ED5D8E4E3224F564900EE6D69BA87D63DE782ADDAE40'; Kind = 'pe'; Optional = $false },
    @{ Pattern = '(^|/)LICENSE\.txt$'; Name = 'sdl3-license.txt'; Sha = '1C040B8271B37E5076359F8FD54240E371114112924D2DF81EF87C7D6A1DFDFD'; Kind = '';   Optional = $true }
)

$fetcher = {
    param($dir, $names, $forced)
    Write-Info "SDL3 $ver, from github.com/libsdl-org/SDL (about 2 MB):"
    $want = @($items | Where-Object { $_.Optional -or ($names -contains $_.Name) })
    Install-ZipItems -Url $url -Dir $dir -Items $want -ArchiveName "SDL3-$ver-win32-x64.zip" -WholeNeed 20MB
}

$code = Invoke-FetchMain {
    $ctx = New-RuntimeContext -ExeDir $ExeDir -Exe $Exe
    Invoke-RuntimeFetch -Id 'sdl' -StateIds @('sdl') -Title "SDL3 $ver" -DefaultSub '' `
        -EnvVar 'REBAR_SDL_PATH' -FallbackSub 'sdl' -NeedBytes 25MB -Fetcher $fetcher -Ctx $ctx `
        -To $To -Force:$Force -Check:$Check -UseFallback:$Fallback
}
exit $code
