# get-mfg-unlocker.ps1 - fetches MFG Unlocker, the external mod that lets DLSS frame generation run on GeForce RTX 20
# and 30 cards (RTX 40/50 use the unlocker built into rebar.exe and need no external file).
#
# WHAT: MFGUnlocker.dll of github.com/dashdogy/MFG-Unlocker (someone else's MIT-licensed mod, about 5 MB; not tested
#       by the Rebar project) and its licence/notice files. Release v1.7.2 is the default (-Version 1.7.3 is also
#       pinned): the zip and the DLL in it are checked against the SHA-256 the mod's author published with that
#       release (SHA256SUMS.txt) and nothing else is kept.
# FROM: https://github.com/dashdogy/MFG-Unlocker/releases/download/v<version>/MFGUnlocker-v<version>.zip
# LICENCE: the mod's own (MIT; any notices in the zip are saved beside the DLL). This repository does not carry it.
# WHERE: <folder of rebar.exe>\mfg\ . rebar.exe looks for winmm.dll or MFGUnlocker.dll in mfg\ beside it, in mfg\ of
#       its parent folder, and in %LOCALAPPDATA%\rebar\{mfg,mfg-unlocker} (apps/rebar/src/mods.rs); it loads the file
#       only with REBAR_MFG_UNLOCKER=1 (the F10 menu's MFG Unlocker row), or REBAR_MFG_UNLOCKER_DLL=<file> names it.
#       It also needs Streamline's files (get-nvidia-dlss.ps1). If mfg\ beside rebar.exe is not writable, -Fallback
#       (or -To) uses %LOCALAPPDATA%\rebar\mfg-unlocker, which rebar.exe finds without any variable.
#
# CHECKS: the zip and the DLL against the published SHA-256, and that the DLL is a 64-bit PE file. (The mod is not
#       Authenticode-signed.) A file that fails is removed, never installed.
#
# USAGE:  get-mfg-unlocker.ps1 [-ExeDir <folder of rebar.exe>] [-Exe <path to rebar.exe>] [-To <folder>] [-Force]
#                              [-Check] [-Fallback] [-Version 1.7.2|1.7.3] [-Proxy <url>] [-Log <file>]
#   -To       the folder to put the file in (default <ExeDir>\mfg)
#   -Check    report only; exit 0 if present and valid (or not needed on this PC), 2 if not
# EXIT CODES: 0 ok (including "already supplied, nothing to do")  1 bad arguments  2 -Check: not present
#             3 network failure  4 verification failure (hash / size / 404)  5 target not writable
#             6 not enough disk space
param(
    [string]$To = '',
    [string]$ExeDir = '',
    [string]$Exe = '',
    [switch]$Force,
    [switch]$Check,
    [switch]$Fallback,
    [string]$Version = '1.7.2',
    [string]$Proxy = '',
    [string]$Log = '',
    [switch]$SkipSignatureCheck
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'get-common.ps1')
Initialize-Fetch -Log $Log -Proxy $Proxy -SkipSignatureCheck:$SkipSignatureCheck

# From each release's SHA256SUMS.txt (the zip's is also GitHub's own digest of the asset).
$releases = @{
    '1.7.2' = @{
        Package = 'E002D624E3E7BA5CEDAB7211043C096FE8F555C30FF43500235A0686C7893F22'
        Module = 'A9B1C01727FA72763BEF8F604E44EC165CE1C98272DE00719572B766A11CF28F'
        Size = 5334929
    }
    '1.7.3' = @{
        Package = '004A22747FD00AA0EA906B5D9A6F2F7EF35578631B7F3849DA73CBA811CD1222'
        Module = 'AE31D1D40AD47C017E7A61C94B40EE828475EBC544BF4A84711C70B7FA46DB7C'
        Size = 0
    }
}

$fetcher = {
    param($dir, $names, $forced)
    $rel = $releases[$Version]
    $url = "https://github.com/dashdogy/MFG-Unlocker/releases/download/v$Version/MFGUnlocker-v$Version.zip"
    Write-Info "MFG Unlocker $Version (someone else's mod), from github.com/dashdogy/MFG-Unlocker (about 5 MB):"
    $zipPart = Join-Path $dir ("MFGUnlocker-v$Version.zip." + $rel.Package.Substring(0, 8).ToLowerInvariant() + '.part')
    $resumed = Test-File $zipPart
    for ($attempt = 1; $attempt -le 2; $attempt++) {
        Receive-File $url $zipPart
        if (-not (Test-File $zipPart) -or (Get-Item -LiteralPath $zipPart).Length -le 0) {
            Remove-Quietly $zipPart
            Stop-Fetch $script:ExitNetwork "The download of $url gave no data."
        }
        $h = Get-Sha256Retry $zipPart
        if ($h -eq $rel.Package) { break }
        Remove-Quietly $zipPart
        if ($attempt -eq 1 -and $resumed) { Write-Info '  the continued download does not match; fetching it again from the start'; $resumed = $false; continue }
        Stop-Fetch $script:ExitVerify "The zip is not the v$Version release (SHA-256 $h, expected $($rel.Package)); removed, not installed."
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = $null
    $dllPart = Join-Path $dir 'MFGUnlocker.dll.part'
    try {
        try { $zip = [IO.Compression.ZipFile]::OpenRead($zipPart) } catch {
            Remove-Quietly $zipPart
            Stop-Fetch $script:ExitVerify "The zip is corrupt ($($_.Exception.Message)); removed. Run this again."
        }
        $entry = $null
        foreach ($e in $zip.Entries) { if ($e.Name -ieq 'MFGUnlocker.dll') { $entry = $e; break } }
        if (-not $entry) { Stop-Fetch $script:ExitVerify 'The zip has no MFGUnlocker.dll.' }
        try { [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $dllPart, $true) } catch [IO.InvalidDataException] {
            Remove-Quietly $dllPart
            Stop-Fetch $script:ExitVerify "MFGUnlocker.dll is corrupt in the zip ($($_.Exception.Message))."
        }
        Assert-Pinned $dllPart 'MFGUnlocker.dll' $rel.Module
        $why = Test-PeFile $dllPart
        if ($why) { Remove-Quietly $dllPart; Stop-Fetch $script:ExitVerify "MFGUnlocker.dll $why; removed." }
        Install-Verified $dllPart (Join-Path $dir 'MFGUnlocker.dll') $rel.Module
        # Its licence and notices (Intel's XeSS data in it is under Intel's licence), kept beside it.
        foreach ($name in 'LICENSE', 'LICENSE.txt', 'NOTICE.md', 'NOTICE.txt', 'README.md', 'README.txt') {
            $doc = $null
            foreach ($e in $zip.Entries) { if ($e.Name -ieq $name) { $doc = $e; break } }
            if ($doc) {
                try { [IO.Compression.ZipFileExtensions]::ExtractToFile($doc, (Join-Path $dir $name), $true) } catch { }
            }
        }
    } finally {
        if ($zip) { $zip.Dispose() }
        Remove-Quietly $zipPart
        Remove-Quietly $dllPart
    }
    Write-Info ("  MFGUnlocker.dll  {0}, v{1}, checked against the published SHA-256" -f (Format-Size (Get-Item -LiteralPath (Join-Path $dir 'MFGUnlocker.dll')).Length), $Version)
}

$code = Invoke-FetchMain {
    if (-not $releases.ContainsKey($Version)) {
        Stop-Fetch $script:ExitUsage "-Version $Version is not pinned here (known: $(@($releases.Keys | Sort-Object) -join ', '))."
    }
    $ctx = New-RuntimeContext -ExeDir $ExeDir -Exe $Exe
    Invoke-RuntimeFetch -Id 'mfg' -StateIds @('mfg') -Title "MFG Unlocker $Version" -DefaultSub 'mfg' `
        -EnvVar '' -FallbackSub 'mfg-unlocker' -FallbackLocalOnly -NeedBytes 40MB -Fetcher $fetcher -Ctx $ctx `
        -To $To -Force:$Force -Check:$Check -UseFallback:$Fallback
}
exit $code
